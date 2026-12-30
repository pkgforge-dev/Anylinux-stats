#!/bin/sh

# download stats for Anylinux-AppImages

set -e

OWNER=pkgforge-dev
README_URL="https://raw.githubusercontent.com/pkgforge-dev/Anylinux-AppImages/refs/heads/main/README.md"
STATS_DIR=./.github
HISTORY_FILE=$STATS_DIR/downloads.history
REPO_HISTORY_FILE=$STATS_DIR/repos.history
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

_update_repo_history() {
	[ -f "$REPO_HISTORY_FILE" ] || : > "$REPO_HISTORY_FILE"
	cutoff=$(date -u -d "$TODAY - 31 days" +%F)
	awk -F'\t' -v d="$TODAY" -v c="$cutoff" '
		$1 != d && $1 >= c
	' "$REPO_HISTORY_FILE" > "$WORKDIR"/repos_history.tmp
	awk -F': ' -v d="$TODAY" '{ print d "\t" $1 "\t" $2 }' \
		"$STATS_DIR"/repos.stats >> "$WORKDIR"/repos_history.tmp
	LC_ALL=C sort "$WORKDIR"/repos_history.tmp > "$REPO_HISTORY_FILE"
}

_make_repo_window() {
	mode=$1
	days=$2
	out=$3
	since=$(date -u -d "$TODAY - $days days" +%F)
	awk -F'\t' -v today="$TODAY" -v since="$since" -v mode="$mode" '
		function days_from_civil(y, m, d, era, yoe, doy, doe) {
			y -= (m <= 2)
			era = int(y / 400)
			yoe = y - era * 400
			doy = int((153 * (m + (m > 2 ? -3 : 9)) + 2) / 5) + d - 1
			doe = yoe * 365 + int(yoe / 4) - int(yoe / 100) + doy
			return era * 146097 + doe - 719468
		}
		function date_days(s, p) {
			split(s, p, "-")
			return days_from_civil(p[1] + 0, p[2] + 0, p[3] + 0)
		}
		NR == FNR {
			sep = index($0, ": ")
			current[substr($0, 1, sep - 1)] = substr($0, sep + 2) + 0
			next
		}
		{
			repo = $2
			d = $1
			v = $3 + 0
			if (!(repo in earliest_date) || d < earliest_date[repo]) {
				earliest_date[repo] = d
				earliest_value[repo] = v
			}
			if (d <= since && (!(repo in old_date) || d > old_date[repo])) {
				old_date[repo] = d
				old_value[repo] = v
			}
		}
		END {
			today_days = date_days(today)
			for (repo in current) {
				if (repo in old_date) {
					d = old_date[repo]
					old = old_value[repo]
				} else if (repo in earliest_date) {
					d = earliest_date[repo]
					old = earliest_value[repo]
				} else {
					d = today
					old = current[repo]
				}
				delta = current[repo] - old
				if (delta < 0) delta = 0
				if (mode == "average") {
					elapsed = today_days - date_days(d)
					if (elapsed < 1) elapsed = 1
					value = int(delta / elapsed)
				} else {
					value = delta
				}
				printf "%s: %d\n", repo, value
			}
		}
	' "$STATS_DIR"/repos.stats "$REPO_HISTORY_FILE" \
		| sort -rnk2 > "$out"
	awk -F': ' '
		BEGIN { printf "{" }
		{ printf "%s\"%s\": %s", (NR > 1 ? ", " : ""), $1, $2 }
		END { print "}" }
	' "$out" > "$out.json"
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
