# Copyright 2026 Next Innovation Architecture, LLC
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# What the core fixes for every agent. Settings can add to these lists but not remove from them. A deny beats every allow.
@{
    # The image for each job, used unless the settings choose another. Always the current tag. The job 'harness' uses the image
    # that harnesses/<name>/harness.psd1 names.
    'images' = @{
        'control' = 'debian:trixie-slim'     # what control is built on
        'worker'  = 'sbx/shell:latest'       # what the worker is built on
        'probe'   = 'curlimages/curl:latest' # used by the tests to try connections
    }

    # The artifact repository that setup runs on the host when the settings list what it may serve. Only 'port' is visible on the
    # host, at 127.0.0.1. No sandbox reaches it: the package MCP server does, over 'network', which has no way out.
    'artifactRepository' = @{
        'image'       = 'sonatype/nexus3:latest'
        'container'   = 'crystal-sandbox-nexus'
        'volume'      = 'crystal-sandbox-nexus-data'
        'network'     = 'crystal-sandbox-packages'
        'port'        = 8081
        'serverImage' = 'mcp/crystal-sandbox/package-server:latest'
        'upstream'    = @{ 'npm' = 'https://registry.npmjs.org'; 'pypi' = 'https://pypi.org'; 'powershell' = 'https://www.powershellgallery.com/api/v2/'; 'docker' = 'https://registry-1.docker.io' }
    }

    # The package sources a worker can be given, by the name used in the settings. Before adding a host, ask whether
    # it can forward a request to a model, or run code for you: proxies, serverless platforms and tunnels can.
    'sources' = @{
        'npm'        = @('registry.npmjs.org:443')
        'pypi'       = @('pypi.org:443', 'files.pythonhosted.org:443')
        'debian'     = @('deb.debian.org:80', 'deb.debian.org:443', 'dhi.io:80')
        'docker-hub' = @(
            'registry-1.docker.io:443', 'auth.docker.io:443'
            'production.cloudflare.docker.com:443', 'production.cloudfront.docker.com:443'
        )
    }

    # An address of each source that answers 200, for the test that the worker can reach it.
    'sourceProbes' = @{
        'npm'        = 'https://registry.npmjs.org/left-pad'
        'pypi'       = 'https://pypi.org/simple/pip/'
        'debian'     = 'http://deb.debian.org/debian/dists/stable/InRelease'
        'docker-hub' = 'https://auth.docker.io/token?service=registry.docker.io'
    }

    # What the setting github opens for a worker: 'hosts' always, and 'cliHosts' where its cli is on. Runs and pull requests
    # come from the first of those, and logs of workflow runs from the second.
    'github' = @{
        'hosts'    = @('github.com:443')
        'cliHosts' = @('api.github.com:443', 'results-receiver.actions.githubusercontent.com:443')
    }

    # Hosts no add-on can open for control: places code can be sent to or run from. Control holds the conversation and the
    # MCP servers, and has no shell; code belongs in the worker.
    'controlNever' = @(
        'github.com', '**.github.com', '**.githubusercontent.com', '**.github.dev', '**.github.io'
        'gitlab.com', '**.gitlab.com', 'bitbucket.org', '**.bitbucket.org', 'codeberg.org', 'dev.azure.com'
        '**.workers.dev', '**.pages.dev', '**.trycloudflare.com', '**.cfargotunnel.com'
        '**.ngrok.com', '**.ngrok.io', '**.ngrok.app', '**.ngrok.dev', '**.ngrok-free.app', '**.ngrok-free.dev'
        '**.loca.lt', '**.localhost.run', '**.devtunnels.ms', '**.ts.net'
        'host.docker.internal'
    )

    # Denied to every worker, so they stay blocked if something broad is allowed later. A new model provider is added here.
    'workerDenyCommon' = @(
        # MCP gateway and services on the host
        'mcp-gateway.docker.internal', 'host.docker.internal'
        # Anthropic, by name and address
        'anthropic.com', '**.anthropic.com', 'claude.ai', '**.claude.ai', 'claude.com', '**.claude.com'
        '160.79.104.0/23', '153.61.224.0/22', '2607:6bc0::/48'
        # Claude through Google Cloud. Through AWS it is in workerNever
        'claude.googleapis.com'
        # Other model providers and relays
        '**.githubcopilot.com', 'models.github.ai'
        '**.openai.com', 'openrouter.ai', '**.openrouter.ai'
        'generativelanguage.googleapis.com', '**.aiplatform.googleapis.com', 'aiplatform.googleapis.com'
        '**.perplexity.ai', '**.groq.com', '**.mistral.ai', '**.deepseek.com', '**.x.ai'
        'vertexai.googleapis.com', 'chatgpt.com', '**.chatgpt.com', '**.nebius.com', '**.cursor.sh', '**.factory.ai', 'opencode.ai', '**.opencode.ai'
        # Places to download models from
        'huggingface.co', '**.huggingface.co', 'hf.co', '**.hf.co', 'ollama.com', '**.ollama.com', '**.ollama.ai'
        'gateway.ai.cloudflare.com', 'api.cloudflare.com', '**.workers.dev'
        # Azure's model endpoints. The rest of Azure is only blocked until the settings or a person allow it
        '**.openai.azure.com', '**.cognitiveservices.azure.com', '**.ai.azure.com', '**.inference.ml.azure.com'
    )

    # Model endpoints that workerAllow can't name. AWS has the region in the middle of a name, and sbx documents wildcards only
    # at the start, so these can't be deny rules: setup refuses them, and Locked Down blocks them. '*' is any text.
    'workerNever' = @(
        'aws-external-anthropic*.api.aws'
        'bedrock*.amazonaws.com*', '*.bedrock*.amazonaws.com*', 'bedrock*.api.aws', '*.bedrock*.api.aws'
        'runtime*.sagemaker*.amazonaws.com*', '*.runtime*.sagemaker*.amazonaws.com*', 'runtime*.sagemaker*.api.aws', '*.runtime*.sagemaker*.api.aws'
    )

    # Must be blocked for every sandbox before setup continues, and for each worker afterwards.
    # Under the Balanced preset several of these are open.
    'mustBeBlocked' = @(
        'api.anthropic.com', 'api.openai.com', 'api.githubcopilot.com', 'models.github.ai'
        'generativelanguage.googleapis.com', 'api.perplexity.ai', 'bedrock-runtime.us-east-1.amazonaws.com'
        'openrouter.ai', 'storage.googleapis.com', 'example.com'
    )
}
