#!/bin/zsh
set -e

HOOK_SCRIPT="$(pwd)/Scripts/codex-island-hook.py"
CODEX_HOOKS_FILE="$HOME/.codex/hooks.json"

echo "=== Registering CodexIsland Hook to $CODEX_HOOKS_FILE ==="

python3 -c "
import json, os

file_path = os.path.expanduser('$CODEX_HOOKS_FILE')
hook_script = '$HOOK_SCRIPT'

data = {'hooks': {}}
if os.path.exists(file_path):
    try:
        with open(file_path) as f:
            data = json.load(f)
    except Exception:
        pass

hooks = data.get('hooks', {})

def add_hook(event_name, cmd_type):
    list_item = hooks.get(event_name, [])
    # Check if codex-island hook already registered
    already = False
    for item in list_item:
        for h in item.get('hooks', []):
            if 'codex-island-hook.py' in h.get('command', ''):
                already = True
                break
    if not already:
        list_item.append({
            '_codex_island': True,
            'hooks': [
                {
                    'command': f'python3 \"{hook_script}\" {cmd_type}',
                    'type': 'command'
                }
            ]
        })
    hooks[event_name] = list_item

add_hook('PermissionRequest', 'permissionrequest')
add_hook('SessionStart', 'sessionstart')
add_hook('Stop', 'stop')
add_hook('UserPromptSubmit', 'userpromptsubmit')

data['hooks'] = hooks

os.makedirs(os.path.dirname(file_path), exist_ok=True)
with open(file_path, 'w') as f:
    json.dump(data, f, indent=2)

print('Successfully registered CodexIsland hooks!')
"

echo "Done!"
