#!/usr/bin/env bash
set -euo pipefail

archive=build/SwiftPili.xcarchive
app="$archive/Products/Applications/SwiftPili.app"
plist=/usr/libexec/PlistBuddy
version=$("$plist" -c 'Print :CFBundleShortVersionString' "$app/Info.plist")
build=$("$plist" -c 'Print :CFBundleVersion' "$app/Info.plist")
commit=$(git rev-parse --short HEAD)
tag=""
ipa=SwiftPili.ipa

if [[ "${GITHUB_REF:?}" == refs/tags/v* ]]; then
	tag=${GITHUB_REF#refs/tags/}
	if [[ "${tag%%-*}" != "v$version" || "$tag" == *[!a-zA-Z0-9._+-]* ]]; then
		echo "::error::Tag $tag does not match the archived version $version or is not a valid version tag."
		exit 1
	fi
	ipa="SwiftPili-$tag.ipa"
fi

# Stage a fresh ZIP so removed files cannot survive a rerun.
stage=$(mktemp -d "$PWD/build/ipa.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/Payload"
cp -R "$app" "$stage/Payload/"
while IFS= read -r -d '' framework; do
	info="$framework/Info.plist"
	[[ -f "$info" ]] || continue
	id=$("$plist" -c 'Print :CFBundleIdentifier' "$info" 2>/dev/null || true)
	if [[ "$id" == *_* ]]; then
		"$plist" -c "Set :CFBundleIdentifier ${id//_/-}" "$info"
	fi
done < <(find "$stage/Payload" -name '*.framework' -type d -print0)

(
	cd "$stage"
	zip -qry "$ipa" Payload
	shasum -a 256 "$ipa" > "$ipa.sha256"
)
bytes=$(wc -c < "$stage/$ipa" | tr -d ' ')
checksum=$(awk '{print $1}' "$stage/$ipa.sha256")
built=$(date -u +%Y-%m-%dT%H:%M:%SZ)
toolchain=$(xcodebuild -version | tr '\n' ' ' | sed 's/[[:space:]]*$//')

{
	echo '### Build Info'
	printf '%s\n' "- **Version**: $version ($build)" "- **Commit**: \`$commit\` (\`$GITHUB_SHA\`)" \
		"- **Built at**: $built" "- **Toolchain**: $toolchain" "- **SHA-256** ($ipa): \`$checksum\`"
	echo
	echo '> Unsigned Release IPA for sideloading.'
} > "$stage/release-notes.md"
cat "$stage/release-notes.md" >> "${GITHUB_STEP_SUMMARY:?}"

# Only version tags prepare a public feed. Branch downloads stay in Actions.
out=build/artifacts
mkdir "$out"
if [[ -n "$tag" ]]; then
	python3 ./scripts/generate-altsource.py \
		--output "$out/altsource.json" --repo "$GITHUB_REPOSITORY" \
		--version "$version" --build-version "$build" --commit "$commit" \
		--download-url "https://github.com/$GITHUB_REPOSITORY/releases/download/$tag/$ipa" \
		--size "$bytes" --sha256 "$checksum" --date "$built" \
		--changelog "$(git log -n 8 --pretty=format:'• %h %s')" \
		--source-url "https://raw.githubusercontent.com/$GITHUB_REPOSITORY/altsource/altsource.json"
	mv "$stage/release-notes.md" "$out/"
fi
mv "$stage/$ipa" "$stage/$ipa.sha256" "$out/"
printf 'artifact=SwiftPili-%s\ntag=%s\n' "$commit" "$tag" >> "${GITHUB_OUTPUT:?}"
