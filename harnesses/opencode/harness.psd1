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

# OpenCode as the harness in control. automation/Harness.ps1 says what each key is for.
@{
    'title'        = 'OpenCode'
    'image'        = 'sbx/opencode:latest'   # OpenCode is copied out of it into control
    'sandboxAgent' = 'opencode'              # what 'sbx create' calls it
    'controlAllow' = @('api.anthropic.com:443')
    'guide'        = 'AGENTS.md'

    # No bridgeCheck and bridgeAdd: the managed file names the bridge, so that nothing else can take its name.
    # No share, folders and private: hostEnvironment isn't supported, because OpenCode's settings folder belongs to root.

    # Shown when setup is done. {0} is the control sandbox.
    'signIn'       = 'OpenCode needs an API key from the Claude Console; a Claude subscription does not work with it. Give it to this sandbox only: sbx secret set anthropic --sandbox {0}'
}
