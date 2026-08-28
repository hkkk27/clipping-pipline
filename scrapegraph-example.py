"""
ScrapeGraphAI example - scrape a PUBLIC webpage with a text prompt.

Two working LLM backends, pick one:

1. Local Ollama (free, no API key, slower, weaker):
   - llama3.2:3b works reasonably well
   - gemma3:1b is too weak - it writes prose instead of JSON, breaking the parser

2. OpenRouter (hosted, needs OPENROUTER_API_KEY env var, faster + more reliable):
   - set the env var yourself before running this script, e.g.:
       PowerShell:  $env:OPENROUTER_API_KEY = "sk-or-..."
       bash:        export OPENROUTER_API_KEY="sk-or-..."
   - never hardcode the key in this file

IMPORTANT: only point this at pages you're allowed to scrape (public pages,
no login wall). Gated platforms (LinkedIn, Instagram, X, Reddit) require
their official APIs and terms-of-service-compliant access, not scraping.
"""

import os

from scrapegraphai.graphs import SmartScraperGraph

USE_OPENROUTER = bool(os.environ.get("OPENROUTER_API_KEY"))

if USE_OPENROUTER:
    # scrapegraphai's built-in provider list doesn't include "openrouter", but
    # OpenRouter exposes an OpenAI-compatible endpoint, so we pass a ready-made
    # LangChain chat model instance instead of a "provider/model" string.
    from langchain_openai import ChatOpenAI

    llm_instance = ChatOpenAI(
        model="meta-llama/llama-3.1-70b-instruct",
        api_key=os.environ["OPENROUTER_API_KEY"],
        base_url="https://openrouter.ai/api/v1",
        temperature=0,
    )
    graph_config = {
        "llm": {
            "model_instance": llm_instance,
            "model_tokens": 100000,
        },
        "verbose": True,
        "headless": True,
    }
else:
    graph_config = {
        "llm": {
            "model": "ollama/llama3.2:3b",
            "temperature": 0,
            "base_url": "http://localhost:11434",  # local Ollama server
        },
        "verbose": True,
        "headless": True,
    }

smart_scraper_graph = SmartScraperGraph(
    prompt=(
        "List the main headings and a one-line summary of each section on this page. "
        "Respond with ONLY raw JSON, no markdown code fences, no backslashes before "
        "numbers, no doubled curly braces. Example shape: "
        '{"sections": [{"heading": "...", "summary": "..."}]}'
    ),
    source="https://en.wikipedia.org/wiki/Web_scraping",
    config=graph_config,
)

result = smart_scraper_graph.run()
print(result)
