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
implement = common + [
    "grok-implement.ps1", "grok-implement.sh", "grok-verify.ps1", "grok-verify.sh",
    "grok-implement-safety.txt", "grok-artifact.ps1", "grok-artifact.sh",
]
references = {"grok-implement": ["imagine.md"]}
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
        ref_names = references.get(skill, [])
        ref_target = os.path.join(skill_root, skill, "references")
        ref_source = os.path.join(repo, "docs", "references")
        if check:
            if not ref_names:
                if os.path.isdir(ref_target):
                    mismatches.append(f"{skill}: unexpected references directory")
            elif not os.path.isdir(ref_target):
                mismatches.append(f"{skill}: references directory missing")
            else:
                for name in ref_names:
                    left = os.path.join(ref_source, name)
                    right = os.path.join(ref_target, name)
                    if not os.path.isfile(right) or not filecmp.cmp(left, right, shallow=False):
                        mismatches.append(f"{skill}: references/{name}")
                for extra in os.listdir(ref_target):
                    if extra not in ref_names:
                        mismatches.append(f"{skill}: unexpected reference {extra}")
        elif ref_names:
            os.makedirs(ref_target, exist_ok=True)
            for extra in os.listdir(ref_target):
                if extra not in ref_names:
                    os.remove(os.path.join(ref_target, extra))
            for name in ref_names:
                shutil.copy2(os.path.join(ref_source, name), os.path.join(ref_target, name))
        elif os.path.isdir(ref_target):
            shutil.rmtree(ref_target)
if mismatches:
    print("\n".join(mismatches))
    sys.exit(1)
print("skill scripts are in sync" if check else "skill scripts synced")
PY
