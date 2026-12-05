if bootstrap = System.get_env("MIX_WORKSPACE_OPS_BOOTSTRAP"), do: Code.require_file(bootstrap)

defmodule LlamaCppSdk.MixProject do
  use Mix.Project

  @version "0.2.0"
  @source_url "https://github.com/nshkrdotcom/llama_cpp_sdk"
  @homepage_url "https://hex.pm/packages/llama_cpp_sdk"

  def project do
    [
      app: :llama_cpp_sdk,
      name: "LlamaCppSdk",
      version: @version,
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      description: description(),
      deps: deps(),
      docs: docs(),
      dialyzer: dialyzer(),
      package: package(),
      source_url: @source_url,
      homepage_url: @homepage_url
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  def application do
    [
      extra_applications: [:logger, :inets, :ssl],
      mod: {LlamaCppSdk.Application, []}
    ]
  end

  defp deps do
    [
      workspace_dep({:self_hosted_inference_core, "~> 0.1.0"}),
      workspace_dep({:execution_plane, "~> 0.3.2"}),
      workspace_dep({:execution_plane_process, "~> 0.3.3"}),
      {:jason, "~> 1.4.5"},
      {:req, "~> 0.7.5"},
      {:plug, "~> 1.20", only: :test},
      {:ex_doc, "~> 0.40.5", only: :dev, runtime: false},
      {:credo, "~> 1.7.19", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4.9", only: :dev, runtime: false}
    ]
  end

  defp description do
    """
    Elixir SDK and self_hosted_inference_core backend for llama.cpp / llama-server,
    providing both a cross-platform HTTP/SSE client and managed boot-spec, probe,
    stop, and endpoint-publication runtime support.
    """
  end

  defp docs do
    [
      main: "overview",
      name: "LlamaCppSdk",
      source_ref: "v#{@version}",
      source_url: @source_url,
      homepage_url: @homepage_url,
      logo: "assets/llama_cpp_sdk.svg",
      assets: %{"assets" => "assets"},
      extras: [
        "README.md": [title: "Overview", filename: "overview"],
        "guides/http_client.md": [title: "HTTP Client & Server Setup"],
        "guides/architecture.md": [title: "Architecture"],
        "guides/boot_spec.md": [title: "Boot Spec"],
        "guides/readiness_and_health.md": [title: "Readiness And Health"],
        "guides/integration_with_self_hosted_inference_core.md": [title: "Kernel Integration"],
        "examples/README.md": [title: "Examples", filename: "examples"],
        "CHANGELOG.md": [title: "Changelog"],
        LICENSE: [title: "License"]
      ],
      groups_for_extras: [
        "Project Overview": [
          "README.md",
          "guides/http_client.md",
          "guides/architecture.md",
          "guides/boot_spec.md",
          "guides/readiness_and_health.md",
          "guides/integration_with_self_hosted_inference_core.md"
        ],
        Examples: [
          "examples/README.md"
        ],
        "Project Reference": [
          "CHANGELOG.md",
          "LICENSE"
        ]
      ],
      groups_for_modules: [
        "Public API": [
          LlamaCppSdk,
          LlamaCppSdk.Client,
          LlamaCppSdk.BootSpec,
          LlamaCppSdk.GovernedAuthority,
          LlamaCppSdk.Error
        ],
        "Backend Runtime": [
          LlamaCppSdk.Backend,
          LlamaCppSdk.CommandBuilder,
          LlamaCppSdk.SSE
        ],
        "Runtime Semantics": [
          LlamaCppSdk.Probes,
          LlamaCppSdk.StopStrategy
        ]
      ]
    ]
  end

  defp workspace_dep(committed) do
    if function_exported?(MixWorkspaceOpsBootstrap, :dep, 2),
      do: apply(MixWorkspaceOpsBootstrap, :dep, [committed, __DIR__]),
      else: committed
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{
        "GitHub" => @source_url,
        "Changelog" => "#{@source_url}/blob/main/CHANGELOG.md",
        "Hex" => @homepage_url,
        "HexDocs" => "https://hexdocs.pm/llama_cpp_sdk"
      },
      files: [
        "lib",
        "guides",
        "examples",
        "assets/*.svg",
        ".formatter.exs",
        "mix.exs",
        "README.md",
        "CHANGELOG.md",
        "LICENSE",
        "AGENTS.md"
      ]
    ]
  end

  defp dialyzer do
    [
      plt_add_apps: [:mix, :ex_unit],
      plt_core_path: "priv/plts/core",
      plt_local_path: "priv/plts",
      flags: [:error_handling, :underspecs]
    ]
  end
end
