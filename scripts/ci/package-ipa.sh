#!/usr/bin/env bash
set -euo pipefail

mode=${1:-release}
config=${BUILD_CONFIG:-Release}
commit=$(git rev-parse --short HEAD)
sha=$(git rev-parse HEAD)
artifact=SwiftPili-$commit
ipa=SwiftPili.ipa
tag=""
channel=SwiftPili
source="https://raw.githubusercontent.com/$GITHUB_REPOSITORY/altsource/altsource.json"

case "$mode" in
	nightly)
		tag=${RELEASE_TAG:?}
		artifact="SwiftPili-$tag-$commit"
		channel="SwiftPili Nightly"
		source="https://github.com/$GITHUB_REPOSITORY/releases/download/$tag/altsource.json"
		if [[ "$tag" != nightly ]]; then channel="SwiftPili ($tag)"; fi
		if [[ "$config" == Debug ]]; then
			ipa="SwiftPili-$tag-debug.ipa"
		elif [[ "$tag" != nightly ]]; then
			ipa="SwiftPili-$tag.ipa"
		fi
		;;
	release)
		if [[ "${GITHUB_REF:?}" == refs/tags/v* ]]; then
			tag=${GITHUB_REF#refs/tags/}
			ipa="SwiftPili-$tag.ipa"
		fi
		;;
	manual) ;;
	*) exit 1 ;;
esac

stage=$(mktemp -d "$PWD/build/ipa.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/Payload"
cp -R build/SwiftPili.xcarchive/Products/Applications/SwiftPili.app "$stage/Payload/"
python3 - "$stage/Payload/SwiftPili.app" > "$stage/version" <<'PY'
import plistlib
import sys
from pathlib import Path

app = Path(sys.argv[1])
for bundle in (app, app / "PlugIns/SwiftPiliWidgets.appex"):
	info = plistlib.loads((bundle / "Info.plist").read_bytes())
	binary = bundle / info["CFBundleExecutable"]
	if not binary.is_file() or not binary.stat().st_size:
		raise SystemExit(f"Missing or empty executable: {binary}")
	if bundle == app:
		print(info["CFBundleShortVersionString"], info["CFBundleVersion"])

for path in app.rglob("*.framework/Info.plist"):
	info = plistlib.loads(path.read_bytes())
	identifier = info.get("CFBundleIdentifier", "")
	if "_" in identifier:
		info["CFBundleIdentifier"] = identifier.replace("_", "-")
		path.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
PY
read -r version build < "$stage/version"
if [[ "$mode" == release && -n "$tag" ]]; then
	if [[ "${tag%%-*}" != "v$version" || "$tag" == *[!a-zA-Z0-9._+-]* ]]; then
		echo "::error::Tag $tag does not match the archived version $version or is not a valid version tag."
		exit 1
	fi
fi

(
	cd "$stage"
	zip -qry "$ipa" Payload
	unzip -tq "$ipa"
	sha256sum "$ipa" > "$ipa.sha256"
)
bytes=$(wc -c < "$stage/$ipa" | tr -d ' ')
checksum=$(awk '{print $1}' "$stage/$ipa.sha256")
built=$(date -u +%Y-%m-%dT%H:%M:%SZ)
toolchain=$(tr '\n' ' ' < build/xcode-version | sed 's/[[:space:]]*$//')

{
	if [[ "$mode" == nightly ]]; then
		echo '### Nightly Build Info'
		printf '%s\n' "- **Branch**: $BRANCH_NAME" "- **Configuration**: $config"
	else
		echo '### Build Info'
	fi
	printf '%s\n' "- **Version**: $version ($build)" "- **Commit**: \`$commit\` (\`$sha\`)" \
		"- **Built at**: $built" "- **Toolchain**: $toolchain" "- **Size**: $bytes bytes" "- **SHA-256** ($ipa): \`$checksum\`"
	echo
	echo "> Unsigned $config IPA for sideloading."
	if [[ "$mode" == nightly ]]; then
		echo
		echo '### Recent Commits'
		git log -n 15 --pretty=format:'- `%h` %s'
		echo
	fi
} > "$stage/release-notes.md"
cat "$stage/release-notes.md" >> "${GITHUB_STEP_SUMMARY:?}"

out=build/artifacts
mkdir "$out"
if [[ -n "$tag" ]]; then
	python3 ./scripts/generate-altsource.py \
		--output "$out/altsource.json" --repo "$GITHUB_REPOSITORY" \
		--version "$version" --build-version "$build" --commit "$commit" \
		--download-url "https://github.com/$GITHUB_REPOSITORY/releases/download/$tag/$ipa" \
		--size "$bytes" --sha256 "$checksum" --date "$built" \
		--changelog "$(git log -n 8 --pretty=format:'• %h %s')" \
		--channel-name "$channel" --source-url "$source"
	mv "$stage/release-notes.md" "$out/"
fi
mv "$stage/$ipa" "$stage/$ipa.sha256" "$out/"
printf 'artifact=%s\ntag=%s\nsha=%s\nshort=%s\nipa=%s\n' "$artifact" "$tag" "$sha" "$commit" "$ipa" >> "${GITHUB_OUTPUT:?}"
