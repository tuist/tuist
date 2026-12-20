defmodule Condukt.Session.TranslateTest do
  use ExUnit.Case, async: true

  alias Condukt.Message
  alias Condukt.Session.Translate
  alias Condukt.SessionStore.Snapshot
  alias ReqLLM.Message.ReasoningDetails

  test "opaque reasoning survives tool translation and snapshot restoration without becoming display text" do
    details = [
      %ReasoningDetails{
        signature: "opaque-state",
        encrypted?: true,
        provider: :openai,
        provider_data: %{"id" => "rs_1", "summary" => []}
      }
    ]

    for calls <- [[], [%{id: "call_1", name: "lookup", arguments: %{"query" => "status"}}]] do
      message = %{ReqLLM.Context.assistant("Looking it up", tool_calls: calls) | reasoning_details: details}

      response = %ReqLLM.Response{
        message: message,
        model: "test-model",
        context: ReqLLM.Context.new(),
        id: "response_1"
      }

      translated = Translate.response_to_message(response)
      snapshot = Snapshot.new(%{messages: [translated]})
      assert {:ok, restored} = snapshot |> :erlang.term_to_binary() |> :erlang.binary_to_term() |> Snapshot.migrate()
      [replayed] = Translate.context(restored.messages, nil, nil).messages
      assert replayed.reasoning_details == details
      assert replayed.tool_calls == message.tool_calls
      assert Condukt.Message.text(translated) == "Looking it up"
      assert Condukt.Message.thinking(translated) == nil
    end
  end

  defmodule SecretRedactor do
    @behaviour Condukt.Redactor

    @impl true
    def redact(text, _opts), do: String.replace(text, "s3cret", "[REDACTED]")
  end

  describe "tool image results" do
    setup do
      calls = [
        %{id: "call_1", name: "read", arguments: %{"path" => "a.png"}},
        %{id: "call_2", name: "read", arguments: %{"path" => "notes.md"}},
        %{id: "call_3", name: "read", arguments: %{"path" => "b.jpg"}}
      ]

      assistant =
        Translate.response_to_message(%ReqLLM.Response{
          message: ReqLLM.Context.assistant("", tool_calls: calls),
          model: "test-model",
          context: ReqLLM.Context.new(),
          id: "response_1"
        })

      %{assistant: assistant}
    end

    test "reach the model as images after the round's results", %{assistant: assistant} do
      messages = [
        Message.user("look"),
        assistant,
        Message.tool_result("call_1", %{type: :image, media_type: "image/png", data: "UE5H", note: "s3cret note"}),
        Message.tool_result("call_2", "# notes"),
        Message.tool_result("call_3", %{type: :image, media_type: "image/jpeg", data: "SlBH"}),
        Message.user("next")
      ]

      [_user, _assistant, first, second, third, images, next] =
        Translate.context(messages, [SecretRedactor], nil).messages

      assert {first.role, first.tool_call_id, text(first)} ==
               {:tool, "call_1", "Image (image/png) attached in the next user message.\n[REDACTED] note"}

      assert {second.role, text(second)} == {:tool, "# notes"}
      assert {third.tool_call_id, text(third)} == {"call_3", "Image (image/jpeg) attached in the next user message."}

      assert images.role == :user

      assert Enum.map(images.content, &{&1.type, &1.text || {&1.media_type, &1.data}}) == [
               {:text, "Image returned by tool call call_1:"},
               {:image, {"image/png", "PNG"}},
               {:text, "Image returned by tool call call_3:"},
               {:image, {"image/jpeg", "JPG"}}
             ]

      assert text(next) == "next"
    end

    test "too large to send inline are replaced with a note", %{assistant: assistant} do
      data = String.duplicate("A", 5 * 1024 * 1024 + 4)

      messages = [
        assistant,
        Message.tool_result("call_1", %{type: :image, media_type: "image/png", data: data}),
        Message.tool_result("call_2", "# notes"),
        Message.tool_result("call_3", "ok")
      ]

      [_assistant, first | rest] = Translate.context(messages, nil, nil).messages

      assert text(first) =~ "[Image omitted: its 5242884 bytes of base64 exceed"
      assert Enum.map(rest, & &1.role) == [:tool, :tool]
    end

    defp text(message), do: Enum.map_join(message.content, &(&1.text || ""))
  end

  describe "llm_opts/2" do
    test "omits every unset option so the provider's own defaults apply" do
      assert Translate.llm_opts([], []) == []
    end

    test "carries the api key, base url, and tools" do
      opts = Translate.llm_opts([api_key: "sk-test", base_url: "https://proxy.test/v1"], [:tool])

      assert opts[:api_key] == "sk-test"
      assert opts[:base_url] == "https://proxy.test/v1"
      assert opts[:tools] == [:tool]
    end

    # A reasoning model spends the output budget thinking before it writes any
    # answer, so a ceiling sized for the answer alone truncates the response
    # mid-thought and returns empty content.
    test "carries an output-token ceiling when one is configured" do
      assert Translate.llm_opts([max_tokens: 16_384], [])[:max_tokens] == 16_384
    end

    test "omits the ceiling when it is unset" do
      refute Keyword.has_key?(Translate.llm_opts([max_tokens: nil], []), :max_tokens)
    end

    test "translates the thinking level into a reasoning effort" do
      assert Translate.llm_opts([thinking_level: :off], [])[:reasoning_effort] == :none
      assert Translate.llm_opts([thinking_level: :high], [])[:reasoning_effort] == :high
      refute Keyword.has_key?(Translate.llm_opts([thinking_level: nil], []), :reasoning_effort)
    end

    test "turns on Anthropic prompt caching with a breakpoint on the last message" do
      for model <- ["anthropic:claude-haiku-4-5", %{provider: :anthropic, id: "claude-haiku-4-5"}] do
        assert Enum.sort(Translate.llm_opts([model: model], [])[:provider_options]) ==
                 [anthropic_cache_messages: true, anthropic_prompt_cache: true]
      end

      refute Keyword.has_key?(Translate.llm_opts([model: "openai:gpt-5"], []), :provider_options)
    end

    test "keeps the caller's own Anthropic cache settings" do
      off = [request_options: [provider_options: [anthropic_prompt_cache: false]], model: "anthropic:claude-haiku-4-5"]
      assert Translate.llm_opts(off, [])[:provider_options] == [anthropic_prompt_cache: false]

      earlier = [
        request_options: [provider_options: [anthropic_cache_messages: -2]],
        model: "anthropic:claude-haiku-4-5"
      ]

      assert Enum.sort(Translate.llm_opts(earlier, [])[:provider_options]) == [
               anthropic_cache_messages: -2,
               anthropic_prompt_cache: true
             ]
    end
  end
end
