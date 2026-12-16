defmodule VeejrWeb.PageHTML do
  @moduledoc """
  This module contains pages rendered by PageController.

  See the `page_html` directory for all templates available.
  """
  use VeejrWeb, :html

  embed_templates "page_html/*"

  defp postcard_brand(assigns) do
    ~H"""
    <a class="brand" href="#home" aria-label="veejr home">
      <svg viewBox="0 0 45 45" aria-hidden="true">
        <path
          fill="currentColor"
          d="M21.8 2C8.5 2 2 8.3 2 20.3c0 7.5 2.8 11.6 8.1 14.7l-1 7.4c-.1 1 .8 1.5 1.7.9L20 38c15.2.9 22-5.7 22-17.7C42 8.2 35.1 2 21.8 2Z"
        />
        <rect x="14" y="17.5" width="16" height="12" rx="3" fill="var(--logo-cut)" />
        <path d="M17 18v-3a5 5 0 0 1 10 0v3" stroke="var(--logo-cut)" stroke-width="3" fill="none" />
      </svg>
      veejr
    </a>
    """
  end
end
