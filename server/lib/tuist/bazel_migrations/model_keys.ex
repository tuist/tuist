defmodule Tuist.BazelMigrations.ModelKeys do
  @moduledoc """
  The model access Zero to Bazel's agent runs on, billed to the user's own
  account. The user picks a provider (`providers/0`): one with a sign-in flow
  connects through it, such as OpenRouter's OAuth PKCE flow, which mints a key
  on the user's OpenRouter account (openrouter.ai/docs/use-cases/oauth-pkce);
  any other takes an API key the user creates on the provider's site and
  pastes. Sign in with ChatGPT (`ChatGPT`) is used only when the user has no
  key.
  """
  import Ecto.Query

  alias Tuist.Accounts.User
  alias Tuist.BazelMigrations.ChatGPT
  alias Tuist.BazelMigrations.ModelKey
  alias Tuist.Repo

  @openrouter_auth_url "https://openrouter.ai/auth"
  @openrouter_keys_url "https://openrouter.ai/api/v1/auth/keys"

  # Providers whose key the user creates on the provider's site and pastes,
  # in display order: where they create it, how Tuist checks it (a model list
  # that needs the key), and the model the agent runs on, as a ReqLLM
  # `provider:model` that Condukt calls with the key from the server.
  @key_providers [
    %{
      id: "anthropic",
      name: "Anthropic",
      key_url: "https://platform.claude.com/settings/keys",
      placeholder: "sk-ant-...",
      check: {"https://api.anthropic.com/v1/models", [{"x-api-key", :key}, {"anthropic-version", "2023-06-01"}]},
      model: "anthropic:claude-opus-5-5"
    },
    %{
      id: "openai",
      name: "OpenAI",
      key_url: "https://platform.openai.com/api-keys",
      placeholder: "sk-...",
      check: {"https://api.openai.com/v1/models", [{"authorization", :bearer}]},
      model: "openai:gpt-6.1-sol"
    },
    %{
      id: "google",
      name: "Google Gemini",
      key_url: "https://aistudio.google.com/apikey",
      placeholder: "AIza...",
      check: {"https://generativelanguage.googleapis.com/v1beta/models", [{"x-goog-api-key", :key}]},
      model: "google:gemini-3.1-pro-preview"
    },
    %{
      id: "xai",
      name: "xAI",
      key_url: "https://console.x.ai/team/default/api-keys",
      placeholder: "xai-...",
      check: {"https://api.x.ai/v1/models", [{"authorization", :bearer}]},
      model: "xai:grok-4.7"
    },
    %{
      id: "mistral",
      name: "Mistral",
      key_url: "https://console.mistral.ai/api-keys",
      placeholder: "",
      check: {"https://api.mistral.ai/v1/models", [{"authorization", :bearer}]},
      model: "mistral:mistral-large-latest"
    },
    %{
      id: "deepseek",
      name: "DeepSeek",
      key_url: "https://platform.deepseek.com/api_keys",
      placeholder: "sk-...",
      check: {"https://api.deepseek.com/models", [{"authorization", :bearer}]},
      model: "deepseek:deepseek-v4-pro"
    },
    %{
      id: "togetherai",
      name: "Together AI",
      key_url: "https://api.together.ai/settings/api-keys",
      placeholder: "",
      check: {"https://api.together.xyz/v1/models", [{"authorization", :bearer}]},
      model: "togetherai:zai-org/GLM-5.3"
    }
  ]

  # A key minted by Sign in with OpenRouter.
  @openrouter_model "openrouter:anthropic/claude-opus-5.5"

  @doc """
  The providers the user picks from, in display order. `connect` is
  `:sign_in` for a provider with a sign-in flow, `:key` for one whose key the
  user pastes, with `key_url` where they create it.
  """
  def providers do
    chatgpt = if ChatGPT.enabled?(), do: [%{id: :chatgpt, name: "ChatGPT", connect: :sign_in}], else: []

    keys =
      Enum.map(@key_providers, fn provider ->
        Map.merge(%{id: String.to_atom(provider.id), connect: :key}, Map.take(provider, [:name, :key_url, :placeholder]))
      end)

    chatgpt ++ keys ++ [%{id: :openrouter, name: "OpenRouter", connect: :sign_in}]
  end

  @doc "A fresh OpenRouter sign-in: `state` and the PKCE verifier stay in the signed session."
  def openrouter_transaction do
    verifier = random(64)
    %{state: random(32), verifier: verifier}
  end

  def openrouter_authorize_url(transaction, callback_url) do
    challenge = :sha256 |> :crypto.hash(transaction.verifier) |> Base.url_encode64(padding: false)

    @openrouter_auth_url <>
      "?" <>
      URI.encode_query(%{
        callback_url: callback_url,
        code_challenge: challenge,
        code_challenge_method: "S256",
        state: transaction.state,
        key_label: "Tuist Zero to Bazel"
      })
  end

  @doc "Exchanges OpenRouter's code for the key it minted on the user's account and stores it."
  def complete_openrouter(%User{} = user, code, transaction) do
    body = %{code: code, code_verifier: transaction.verifier, code_challenge_method: "S256"}

    case Req.post(@openrouter_keys_url, json: body, retry: false, redirect: false, receive_timeout: 15_000) do
      {:ok, %{status: 200, body: %{"key" => key}}} when is_binary(key) and key != "" -> put(user, "openrouter", key)
      _ -> {:error, :openrouter_exchange_failed}
    end
  end

  @doc "Stores a pasted API key for a key provider (`providers/0`) after the provider accepts it."
  def put_key(%User{} = user, provider, key) when is_binary(provider) and is_binary(key) do
    key = String.trim(key)

    with {:ok, %{check: check}} <- key_provider(provider),
         true <- or_error(key != "" and byte_size(key) <= 512 and not String.match?(key, ~r/\s/), :invalid_key),
         :ok <- check_key(check, key) do
      put(user, provider, key)
    end
  end

  defp key_provider(id) do
    case Enum.find(@key_providers, &(&1.id == id)) do
      nil -> {:error, :unknown_provider}
      provider -> {:ok, provider}
    end
  end

  defp or_error(false, reason), do: {:error, reason}
  defp or_error(value, _reason), do: value

  # Google and xAI answer a bad key with 400, the others with 401 or 403.
  defp check_key({url, headers}, key) do
    headers =
      Enum.map(headers, fn
        {name, :key} -> {name, key}
        {name, :bearer} -> {name, "Bearer " <> key}
        header -> header
      end)

    case Req.get(url, headers: headers, retry: false, redirect: false, receive_timeout: 10_000) do
      {:ok, %{status: 200}} -> :ok
      {:ok, %{status: status}} when status in [400, 401, 403] -> {:error, :invalid_key}
      _ -> {:error, :unavailable}
    end
  end

  @doc "A provider's display name, such as \"Anthropic\"."
  def provider_name(provider) do
    case to_string(provider) do
      "openrouter" ->
        "OpenRouter"

      "chatgpt" ->
        "ChatGPT"

      id ->
        case key_provider(id) do
          {:ok, %{name: name}} -> name
          _ -> nil
        end
    end
  end

  def get(%User{id: user_id}), do: Repo.get_by(ModelKey, user_id: user_id)

  def delete(%User{id: user_id}) do
    Repo.delete_all(from(k in ModelKey, where: k.user_id == ^user_id))
    :ok
  end

  @doc "The provider the user's runs use, such as `:openrouter` or `:chatgpt`, or `nil`."
  def provider(%User{id: user_id} = user) do
    case Repo.one(from(k in ModelKey, where: k.user_id == ^user_id, select: k.provider)) do
      nil -> if ChatGPT.connected?(user), do: :chatgpt
      provider -> String.to_existing_atom(provider)
    end
  end

  @doc """
  The model access for one of the user's own runs. A stored key runs the
  Condukt agent on the server (`harness: :condukt`, with the ReqLLM `model`
  and the key); a ChatGPT connection runs Codex on the ChatGPT plan
  (`harness: :codex`).
  """
  def agent_provider(%User{} = user) do
    case get(user) do
      %ModelKey{provider: "openrouter", key: key} ->
        {:ok, %{harness: :condukt, model: @openrouter_model, token: key}}

      %ModelKey{provider: provider, key: key} ->
        {:ok, %{model: model}} = key_provider(provider)
        {:ok, %{harness: :condukt, model: model, token: key}}

      nil ->
        with {:ok, token} <- ChatGPT.access_token(user) do
          {:ok, %{harness: :codex, token: token}}
        end
    end
  end

  @doc "Every credential of the user's that an agent's files must not contain."
  def secrets(%User{} = user) do
    keys =
      case get(user) do
        nil -> []
        %ModelKey{key: key} -> [key]
      end

    case ChatGPT.connection(user) do
      nil -> keys
      connection -> keys ++ Enum.reject([connection.access_token, connection.refresh_token], &is_nil/1)
    end
  end

  defp put(user, provider, key) do
    %ModelKey{}
    |> Ecto.Changeset.change(user_id: user.id, provider: provider, key: key)
    |> Repo.insert(on_conflict: {:replace, [:provider, :key, :updated_at]}, conflict_target: :user_id)
  end

  defp random(bytes), do: bytes |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
end
