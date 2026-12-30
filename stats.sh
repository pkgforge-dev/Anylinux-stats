#!/bin/sh

# download stats for Anylinux-AppImages

set -e

OWNER=pkgforge-dev
README_URL="https://raw.githubusercontent.com/pkgforge-dev/Anylinux-AppImages/refs/heads/main/README.md"
STATS_DIR=./.github
HISTORY_FILE=$STATS_DIR/downloads.history
REPO_HISTORY_FILE=$STATS_DIR/repos.diff.history
WORKDIR=""
TODAY=""
TOTAL=0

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
	| grep -oiE "$OWNER/[A-Za-z0-9._-]*appimage[A-Za-z0-9._-]*" \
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
		return 1
	fi

	if ! count=$(printf '%s' "$json" | jq '[.[].assets[].download_count] | add // 0'); then
		_warn "could not parse $repo"
		return 1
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

_update_history() {
	[ -f "$HISTORY_FILE" ] || : > "$HISTORY_FILE"
	grep -v "^$TODAY: " "$HISTORY_FILE" > "$WORKDIR"/history.tmp || :
	printf '%s: %s\n' "$TODAY" "$TOTAL" >> "$WORKDIR"/history.tmp
	LC_ALL=C sort "$WORKDIR"/history.tmp > "$HISTORY_FILE"
}

_backfill_repo_history() {
	[ -d .git ] || return 0
	[ -f "$REPO_HISTORY_FILE" ] || : > "$REPO_HISTORY_FILE"
	date_count=$(cut -f1 "$REPO_HISTORY_FILE" | LC_ALL=C sort -u | wc -l)
	[ "$date_count" -lt 30 ] || return 0

	cutoff=$(date -u -d "$TODAY - 32 days" +%F)
	git log --format='%H %as' -- "$STATS_DIR"/repos.stats \
		| awk -v c="$cutoff" '$2 >= c && !seen[$2]++ { print $2, $1 }' \
		| LC_ALL=C sort > "$WORKDIR"/backfill.map
	[ -s "$WORKDIR"/backfill.map ] || return 0

	: > "$WORKDIR"/backfill.tsv
	prev_snap=""
	while read -r d c; do
		snap="$WORKDIR"/snapshot."$d"
		if ! git show "$c:$STATS_DIR/repos.stats" > "$snap" 2>/dev/null; then
			continue
		fi
		if [ -n "$prev_snap" ]; then
			awk -F': ' -v d="$d" '
				FILENAME == ARGV[1] { old[$1] = $2; next }
				{
					daily = $2 - old[$1]
					if (daily < 0) daily = 0
					print d "\t" $1 "\t" daily
				}
			' "$prev_snap" "$snap" >> "$WORKDIR"/backfill.tsv
		fi
		prev_snap=$snap
	done < "$WORKDIR"/backfill.map

	[ -s "$WORKDIR"/backfill.tsv ] || return 0

	awk -F'\t' '
		FILENAME == ARGV[1] { covered[$1] = 1; next }
		!($1 in covered)
	' "$WORKDIR"/backfill.tsv "$REPO_HISTORY_FILE" > "$WORKDIR"/history.keep
	cat "$WORKDIR"/history.keep "$WORKDIR"/backfill.tsv \
		| LC_ALL=C sort > "$WORKDIR"/repo_history.sorted
	mv "$WORKDIR"/repo_history.sorted "$REPO_HISTORY_FILE"
}

_update_repo_history() {
	[ -f "$REPO_HISTORY_FILE" ] || : > "$REPO_HISTORY_FILE"
	cutoff=$(date -u -d "$TODAY - 30 days" +%F)
	awk -F'\t' -v c="$cutoff" '$1 >= c' \
		"$REPO_HISTORY_FILE" > "$WORKDIR"/repos_history.tmp
	awk -F': ' -v d="$TODAY" '{ print d "\t" $1 "\t" $2 }' \
		"$STATS_DIR"/repos.stats.diff >> "$WORKDIR"/repos_history.tmp
	LC_ALL=C sort "$WORKDIR"/repos_history.tmp > "$WORKDIR"/repos_history.sorted
	mv "$WORKDIR"/repos_history.sorted "$REPO_HISTORY_FILE"
}

_make_repo_window() {
	mode=$1
	days=$2
	out=$3
	since=$(date -u -d "$TODAY - $((days - 1)) days" +%F)
	awk -F'\t' -v since="$since" -v mode="$mode" -v days="$days" '
		FILENAME == ARGV[1] {
			sep = index($0, ": ")
			current[substr($0, 1, sep - 1)] = 1
			next
		}
		$1 >= since {
			sum[$2] += $3 + 0
		}
		END {
			for (repo in current) {
				value = sum[repo] + 0
				if (mode == "average") value = int(value / days)
				printf "%s: %d\n", repo, value
			}
		}
	' "$STATS_DIR"/repos.stats "$REPO_HISTORY_FILE" > "$WORKDIR"/window.tmp
	sort -rnk2 "$WORKDIR"/window.tmp > "$out"
	jq -Rn -c '
		def compact:
			if . >= 1000000000 then ((. / 1000000000) | round | tostring) + "B"
			elif . >= 1000000 then ((. / 1000000) | round | tostring) + "M"
			elif . >= 1000 then ((. / 1000) | round | tostring) + "k"
			else tostring
			end;
		[inputs | split(": ") | {(.[0]): (.[1] | tonumber | compact)}] | add // {}
	' < "$out" > "$out.json"
}

_history_entry() {
	days=$1
	since=$(date -u -d "$TODAY - $days days" +%F)
	awk -F': ' -v d="$since" '$1 <= d { entry=$0 } END { print entry }' \
		"$HISTORY_FILE"
}

_daily_average() {
	entry=$(_history_entry "$1")
	[ -n "$entry" ] || entry=$(head -n 1 "$HISTORY_FILE")
	old_date=${entry%%: *}
	old_total=${entry#*: }
	elapsed=$(( ($(date -u -d "$TODAY" +%s) - $(date -u -d "$old_date" +%s)) / 86400 ))
	[ "$elapsed" -gt 0 ] || elapsed=1
	delta=$(( TOTAL - old_total ))
	[ "$delta" -ge 0 ] || delta=0
	echo $(( delta / elapsed ))
}

_downloads_since() {
	entry=$(_history_entry "$1")
	[ -n "$entry" ] || entry=$(head -n 1 "$HISTORY_FILE")
	old_total=${entry#*: }
	delta=$(( TOTAL - old_total ))
	[ "$delta" -ge 0 ] || delta=0
	echo "$delta"
}

_write_badge() {
	file=$1
	label=$2
	message=$3
	color=$4
	cat <<-EOF > "$STATS_DIR"/"$file"
	{
	  "schemaVersion": 1,
	  "label": "$label",
	  "message": "$message",
	  "color": "$color"
	}
	EOF
}

_make_badges() {
	TOTAL=$(awk -F': ' '{sum += $2} END {print sum}' "$STATS_DIR"/repos.stats)
	TODAY=$(date -u +%F)
	_update_history
	_backfill_repo_history
	_update_repo_history
	_make_repo_window average 7 "$STATS_DIR"/repos.stats.7d
	_make_repo_window total 30 "$STATS_DIR"/repos.stats.monthly

	_echo "Total: $TOTAL"
	_write_badge badge.json "Downloads" "$TOTAL" "blue"
	_write_badge badge-daily-7d.json "Daily downloads average (7d)" \
		"$(_daily_average 7)" "brightgreen"
	_write_badge badge-daily-30d.json "Daily downloads average (30d)" \
		"$(_daily_average 30)" "brightgreen"
	_write_badge badge-7d-total.json "Downloads last 7 days" \
		"$(_downloads_since 7)" "blue"
}

case "${1-}" in
	--get-repo)
		_get_repo_count "$2" || exit 1
		exit 0
		;;
esac

WORKDIR=$(mktemp -d)
trap _cleanup INT TERM EXIT

curl -fsSL --retry 3 --retry-delay 2 --max-time 60 "$README_URL" -o "$WORKDIR"/README.md

cp "$STATS_DIR"/repos.stats "$WORKDIR"/stats.prev

REPOS=$(_get_repos)
if [ -z "$REPOS" ]; then
	_warn "no repos found in README"
	exit 1
fi

if ! printf '%s\n' "$REPOS" | xargs -P 4 -n 1 sh "$0" --get-repo \
	> "$WORKDIR"/results.tsv; then
	_warn "failed to fetch stats for all repos"
	exit 1
fi

expected=$(( $(printf '%s\n' "$REPOS" | wc -l) ))
actual=$(( $(wc -l < "$WORKDIR"/results.tsv) ))
if [ "$actual" -ne "$expected" ]; then
	_warn "fetched stats for $actual of $expected repos"
	exit 1
fi

_merge_stats
_make_diff
_make_badges
