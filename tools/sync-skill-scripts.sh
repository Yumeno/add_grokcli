#!/usr/bin/env bash
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
repo="$(cd "$here/.." && pwd -P)"
check=0
[[ "${1:-}" == "--check" ]] && check=1
python3 - "$repo" "$check" <<'PY'
import filecmp, os, shutil, sys
repo, check = sys.argv[1], sys.argv[2] == "1"
source = os.path.join(repo, "scripts")
common = ["grok-wrapper.ps1", "grok-wrapper.sh"]
implement = common + ["grok-implement.ps1", "grok-implement.sh", "grok-verify.ps1", "grok-verify.sh", "grok-implement-safety.txt"]
mismatches = []
for root_name in (".agents", ".claude"):
    skill_root = os.path.join(repo, root_name, "skills")
    if not os.path.isdir(skill_root):
        continue
    for skill in sorted(os.listdir(skill_root)):
        expected = implement if skill == "grok-implement" else common
        target = os.path.join(skill_root, skill, "scripts")
        if check:
            if not os.path.isdir(target):
                mismatches.append(f"{skill}: scripts directory missing")
                continue
            for name in expected:
                left = os.path.join(source, name)
                right = os.path.join(target, name)
                if not os.path.isfile(right) or not filecmp.cmp(left, right, shallow=False):
                    mismatches.append(f"{skill}: {name}")
            for extra in os.listdir(target):
                if extra not in expected:
                    mismatches.append(f"{skill}: unexpected {extra}")
        else:
            os.makedirs(target, exist_ok=True)
            for extra in os.listdir(target):
                if extra not in expected:
                    os.remove(os.path.join(target, extra))
            for name in expected:
                shutil.copy2(os.path.join(source, name), os.path.join(target, name))
if mismatches:
    print("\n".join(mismatches))
    sys.exit(1)
print("skill scripts are in sync" if check else "skill scripts synced")
PY
