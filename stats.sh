#!/bin/sh

# download stats for Anylinux-AppImages

set -e

OWNER=pkgforge-dev
README_URL="https://raw.githubusercontent.com/pkgforge-dev/Anylinux-AppImages/refs/heads/main/README.md"
STATS_DIR=./.github
WORKDIR=""

_echo() {
	printf '%s\n' "$*"
}

_warn() {
	>&2 printf 'WARNING: %s\n' "$*"
}

_cleanup() {
	[ -n "$WORKDIR" ] || return 0
	rm -rf "$WORKDIR"
}

_get_repos() {
	awk '/APPS_LIST_START/{p=1; next}/APPS_LIST_END/{p=0} p' \
		"$WORKDIR"/README.md \
	| grep -oE "$OWNER/[A-Za-z0-9._-]+" \
	| sed "s|$OWNER/||" \
	| LC_ALL=C sort -u
}

_get_repo_count() {
	repo=$1
	api_url="https://api.github.com/repos/$OWNER/$repo/releases?per_page=100"

	if ! json=$(curl -fsSL --compressed --retry 3 --retry-delay 2 \
		--max-time 60 \
		-H "Authorization: Bearer $GITHUB_TOKEN" \
		-H "Accept: application/vnd.github+json" \
		"$api_url"); then
		_warn "could not fetch $repo"
		return 0
	fi

	if ! count=$(printf '%s' "$json" | jq '[.[].assets[].download_count] | add // 0'); then
		_warn "could not parse $repo"
		return 0
	fi

	printf '%s\t%s\n' "$repo" "$count"
}

_merge_stats() {
	# preserve repos no longer in the README by starting from old stats
	awk -F': ' '{print $1 "\t" $2}' "$STATS_DIR"/repos.stats > "$WORKDIR"/values.tsv
	cat "$WORKDIR"/results.tsv >> "$WORKDIR"/values.tsv
	awk -F'\t' '
		NF { value[$1] = $2 }
		END { for (repo in value) print repo ": " value[repo] }
		' "$WORKDIR"/values.tsv | LC_ALL=C sort > "$STATS_DIR"/repos.stats
	sort -rnk2 "$STATS_DIR"/repos.stats > "$STATS_DIR"/repos.stats.bytotal
}

_make_diff() {
	awk -F': ' '
	NR==FNR { old[$1] = $2; next }
	{
		daily = $2 - old[$1]
		if (daily < 0) daily = 0
		print $1 ": " daily
	}
	' "$WORKDIR"/stats.prev "$STATS_DIR"/repos.stats | sort -rnk2 > "$STATS_DIR"/repos.stats.diff
}

_make_badge() {
	total=$(awk -F': ' '{sum += $2} END {print sum}' "$STATS_DIR"/repos.stats)
	_echo "Total: $total"
	cat <<-EOF > "$STATS_DIR"/badge.json
	{
	  "schemaVersion": 1,
	  "label": "Downloads",
	  "message": "$total",
	  "color": "blue"
	}
	EOF
}

case "${1-}" in
	--get-repo)
		_get_repo_count "$2"
		exit 0
		;;
esac

WORKDIR=$(mktemp -d)
trap _cleanup INT TERM EXIT

curl -fsSL --retry 3 --retry-delay 2 --max-time 60 "$README_URL" -o "$WORKDIR"/README.md

cp "$STATS_DIR"/repos.stats "$WORKDIR"/stats.prev

REPOS=$(_get_repos)
printf '%s\n' "$REPOS" | xargs -P 4 -n 1 sh "$0" --get-repo > "$WORKDIR"/results.tsv

_merge_stats
_make_diff
_make_badge
