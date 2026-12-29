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

# What Find-PersonalText looks for, besides e-mail addresses and paths in a user's folder.
#
# Names of people, agents and projects don't belong in this file, because it is in the repository. Put them in
# tests/names.local.txt, one on each line; git ignores that file. Without it, names aren't looked for.
@{
    # Parts of one person's setup: a memory system and connectors. Regular expressions; case doesn't matter. An add-on
    # is the place for things like these, so files under addons/ may have them.
    'Terms'      = @(
        'neo4j', '\bcypher\b', 'memory-?hooks', 'agent-memory'
        '\bamplitude\b', '\batlassian\b', '\bbigquery\b', '\beasel\b', 'plugin_data_', '\bmy-connectors\b'
    )

    # Files that may have the terms, and why. An exception that is no longer needed fails the check.
    'Exceptions' = @{
        'tests/personal.psd1' = 'this list'
    }
}
