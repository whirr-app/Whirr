#!/usr/bin/env bash
set -euo pipefail

script_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repository_root="$(cd "$script_directory/.." && pwd)"

lint=(swift format lint --configuration "$repository_root/.swift-format" --strict --parallel)
if [[ "${WHIRR_FORMAT_CACHE:-0}" == 1 && -f "$script_directory/lib/format-cache.py" ]]; then
  exec python3 "$script_directory/lib/format-cache.py" "${lint[@]}"
fi

swift_files=()
while IFS= read -r -d '' file; do
  swift_files+=("$file")
done < <("$script_directory/swift-sources.sh")

if ((${#swift_files[@]} > 0)); then
  "${lint[@]}" "${swift_files[@]}"
fi
