defmodule MLDSA.MixProject do
  use Mix.Project

  def project do
    [
      app: :mldsa,
      version: "0.1.0",
      elixir: "~> 1.16",
      compilers: [:elixir_make] ++ Mix.compilers(),
      make_targets: ["all"],
      make_clean: ["clean"],
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [extra_applications: [:crypto]]
  end

  defp deps do
    [
      {:elixir_make, "~> 0.10", runtime: false}
    ]
  end
end
