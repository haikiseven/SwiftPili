#!/usr/bin/env bash
set -euo pipefail

[[ "${GITHUB_REF:?}" == refs/tags/v* ]] || exit 1
tag=${GITHUB_REF#refs/tags/}
ipa="SwiftPili-$tag.ipa"
cd build/artifacts
[[ -s "$ipa" && -s altsource.json && -s release-notes.md ]]
sha256sum -c "$ipa.sha256"

if gh release view "$tag" >/dev/null 2>&1; then
	gh release upload "$tag" "$ipa" "$ipa.sha256" altsource.json --clobber
else
	flags=(--latest)
	if [[ "$tag" == *-* ]]; then
		flags=(--prerelease --latest=false)
	fi
	gh release create "$tag" "$ipa" "$ipa.sha256" altsource.json \
		--verify-tag --title "SwiftPili $tag" --generate-notes --notes-file release-notes.md "${flags[@]}"
fi

# The subscription branch intentionally holds only the current feed.
blob=$(git hash-object -w altsource.json)
tree=$(printf '100644 blob %s\taltsource.json\n' "$blob" | git mktree)
commit=$(git -c user.name='github-actions[bot]' \
	-c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
	commit-tree "$tree" -m "chore(altsource): publish $tag")
git push origin "$commit:refs/heads/altsource" --force
