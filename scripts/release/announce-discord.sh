#!/usr/bin/env bash
# Announce a published release in Discord, or check that the webhook works
# without posting anything.
#
#   scripts/release/announce-discord.sh post v1.2.3
#   scripts/release/announce-discord.sh post v1.2.3 --features-only
#   scripts/release/announce-discord.sh check
#
# --features-only announces only a release whose notes have a Features or a
# breaking-changes section, and shows just those: benchhud cuts a release for
# every fix. intake announces every release and doesn't use it.
#
# DISCORD_RELEASES_WEBHOOK is the webhook's address. Unset means there's
# nothing to announce to (forks), and that's not an error. The address is a
# secret: anyone who has it can post. So it goes to curl on stdin, never in
# its arguments, and nothing here prints it.
#
# `post` reads the release with gh, so it needs GH_TOKEN and GH_REPO. It
# doesn't retry: a timeout can hide a post that worked, and two announcements
# are worse than a failed job you can run again.
#
# Adapted from burnwright's; kept the same as benchhud's apart from the name.
set -euo pipefail

# The app's name as it writes it (formal_name in pyproject.toml).
name="benchhud intake"

die() { echo "::error::$*" >&2; exit 1; }
usage="usage: $0 post <tag> [--features-only] | check"

mode="${1:-}"
tag="${2:-}"
features_only=false
case "$mode" in
  post)
    [ -n "$tag" ] || die "$usage"
    case "${3:-}" in
      "") ;;
      --features-only) features_only=true ;;
      *) die "$usage" ;;
    esac
    ;;
  check) ;;
  *) die "$usage" ;;
esac

webhook="${DISCORD_RELEASES_WEBHOOK:-}"
if [ -z "$webhook" ]; then
  echo "::notice::DISCORD_RELEASES_WEBHOOK isn't set, so nothing goes to Discord."
  exit 0
fi
[[ "$webhook" =~ ^https://(discord|discordapp)\.com/api/webhooks/[0-9]+/[A-Za-z0-9_-]+$ ]] ||
  die "DISCORD_RELEASES_WEBHOOK isn't a Discord webhook address."

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# call <query> <curl args...>: prints the HTTP status, leaves the answer in
# $work/answer.
call() {
  local query="$1"
  shift
  printf 'url = "%s%s"\n' "$webhook" "$query" |
    curl --config - --silent --show-error --max-time 30 \
      --output "$work/answer" --write-out '%{http_code}' "$@"
}

if [ "$mode" = check ]; then
  # Discord answers with the webhook's details, address included. Don't print it.
  status="$(call "")" || die "Couldn't reach Discord."
  [ "$status" = 200 ] || die "Discord doesn't know this webhook (HTTP $status)."
  echo "The Discord webhook works. Nothing was posted."
  exit 0
fi

gh release view "$tag" --json body,url,isDraft,isPrerelease > "$work/release.json"
if [ "$(jq '.isDraft or .isPrerelease' "$work/release.json")" = true ]; then
  echo "::notice::$tag is a draft or a pre-release, so it isn't announced."
  exit 0
fi

# No commit links, and each change once: a merge commit that repeats its PR's
# subject puts the same line in the notes twice, with two commit links, and a
# breaking change is listed under BREAKING CHANGES and again under its type.
# The first one stays, and a heading left with nothing under it goes.
jq -r .body "$work/release.json" | tr -d '\r' |
  sed -E 's/ \(\[[0-9a-f]{7,40}\]\([^)]*\)\)//g' |
  awk '!/^\* / || !seen[$0]++' |
  awk '/^#/ { head = $0; next } head != "" && /^\* / { print head; head = "" } head == ""' > "$work/body"
more=0
if [ "$features_only" = true ]; then
  shown='^### (Features|⚠ BREAKING CHANGES)$'
  if ! grep -qE "$shown" "$work/body"; then
    echo "::notice::$tag has no new features or breaking changes, so it isn't announced."
    exit 0
  fi
  # Everything else is counted, not shown.
  more="$(awk -v shown="$shown" '/^#/ { other = ($0 !~ shown) } other && /^\* /' "$work/body" | wc -l | tr -d ' ')"
  awk -v shown="$shown" '/^#/ { keep = ($0 ~ shown) } keep' "$work/body" > "$work/kept"
  mv "$work/kept" "$work/body"
fi

# release-please's notes, made to read well in Discord: no version heading (the
# title has it), no scopes, and cut between lines if it's long. The cut reads
# to the end: stopping early breaks the pipe, and pipefail fails the job.
sed -E \
  -e '/^## /d' \
  -e 's/^### (.*)$/**\1**/' \
  -e 's/^\* (\*\*[^*]+:\*\* )?/• /' "$work/body" |
  awk 'NF { if (/^\*\*/ && n) print ""; print; n++ }' |
  awk '{ size += length($0) + 1; if (size > 1500) { if (!cut) print "…"; cut = 1; next } print }' > "$work/notes"
case "$more" in
  0) ;;
  1) printf '\nPlus one fix or other change.\n' >> "$work/notes" ;;
  *) printf '\nPlus %s fixes and other changes.\n' "$more" >> "$work/notes" ;;
esac

jq -n --arg title "$name $tag" --rawfile notes "$work/notes" --slurpfile release "$work/release.json" '{
  allowed_mentions: { parse: [] },
  embeds: [{
    title: $title,
    url: $release[0].url,
    description: ($notes + "\n[Download it](\($release[0].url))")
  }]
}' > "$work/message.json"

# wait=true makes Discord say whether the message really went out.
status="$(call "?wait=true" --header 'Content-Type: application/json' \
  --data-binary "@$work/message.json")" ||
  die "Couldn't tell if Discord got the announcement. Look in the channel before running this again."
[ "$status" = 200 ] ||
  die "Discord refused the announcement (HTTP $status): $(jq -r '.message // empty' "$work/answer" 2>/dev/null || true)"
echo "Announced $tag on Discord."
