#!/bin/sh

# check for repos listed in the README that have no recent release

set -e

OWNER=pkgforge-dev
STATS_DIR=./.github
CUTOFF=$(date -d "60 days ago" +%s)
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

_check_repo() {
	repo=$1
	api_url="https://api.github.com/repos/$OWNER/$repo/releases/latest"
	release_date=""

	if ! json=$(curl -fsSL --compressed --retry 3 --retry-delay 2 \
		--max-time 60 \
		-H "Authorization: Bearer $GITHUB_TOKEN" \
		-H "Accept: application/vnd.github+json" \
		"$api_url" 2>/dev/null); then
		:
	else
		if ! release_date=$(printf '%s' "$json" | jq -r '.published_at // ""'); then
			release_date=""
		fi
	fi

	if [ -z "$release_date" ] || [ "$release_date" = "null" ]; then
		_warn "no stable release found for $repo"
		printf '%s\n' "$repo"
		return 0
	fi

	release_ts=$(date -d "$release_date" +%s)
	if [ "$release_ts" -lt "$CUTOFF" ]; then
		printf '%s\n' "$repo"
	fi
}

case "${1-}" in
	--check-repo)
		_check_repo "$2"
		exit 0
		;;
esac

WORKDIR=$(mktemp -d)
trap _cleanup INT TERM EXIT

REPOS=$(awk -F': ' '{print $1}' "$STATS_DIR"/repos.stats)
printf '%s\n' "$REPOS" | xargs -P 4 -n 1 sh "$0" --check-repo > "$WORKDIR"/outdated.tmp
LC_ALL=C sort -u "$WORKDIR"/outdated.tmp > "$STATS_DIR"/outdated.repos

_echo "Outdated repos:"
cat "$STATS_DIR"/outdated.repos
