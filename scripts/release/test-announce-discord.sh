#!/usr/bin/env bash
# Test announce-discord.sh with stand-ins for curl and gh, so it needs no
# webhook, no secrets and no network.
#
#   scripts/release/test-announce-discord.sh
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

mkdir "$work/bin"

# curl: logs its arguments and stdin, keeps the message, answers $STATUS.
cat > "$work/bin/curl" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$WORK/args"
cat >> "$WORK/stdin"
while [ $# -gt 0 ]; do
  case "$1" in
    --output) out="$2"; shift ;;
    --data-binary) cp "${2#@}" "$WORK/sent.json"; shift ;;
  esac
  shift
done
[ "$STATUS" != timeout ] || exit 28
echo '{"message":"Unknown Webhook","token":"sekrit-token"}' > "$out"
printf '%s' "$STATUS"
EOF
cat > "$work/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "$*" >> "$WORK/gh"
cat "$WORK/release.json"
EOF
chmod +x "$work/bin/"*

# release <draft> <prerelease> <notes>
release() {
  # The notes go through a file: the biggest test is too long for an argument.
  printf '%s' "$3" > "$work/notes.md"
  jq -n --argjson draft "$1" --argjson pre "$2" --rawfile body "$work/notes.md" \
    '{body: $body, url: "https://example.test/v1.2.3", isDraft: $draft, isPrerelease: $pre}' > "$work/release.json"
}

# run <webhook> <http status> <args...>: sets $rc and $log.
run() {
  local webhook="$1" status="$2"
  shift 2
  rm -f "$work/args" "$work/stdin" "$work/sent.json" "$work/gh"
  rc=0
  log="$(env -i PATH="$work/bin:$PATH" WORK="$work" STATUS="$status" \
    DISCORD_RELEASES_WEBHOOK="$webhook" "$here/announce-discord.sh" "$@" 2>&1)" || rc=$?
  ! grep -q sekrit <<<"$log" || fail "printed the webhook's secret: $log"
  if [ -e "$work/args" ] && grep -q sekrit "$work/args"; then
    fail "put the webhook's secret in curl's arguments"
  fi
}

description() { jq -r '.embeds[0].description' "$work/sent.json"; }

hook="https://discord.com/api/webhooks/123/sekrit-token"
notes='## [1.2.3](https://example.test/compare) (2026-01-01)


### Features

* **ui:** show @everyone a "bigger" window ([#5](https://example.test/5)) ([3bd01ce](https://example.test/c/3bd01ce))


### Bug Fixes

* stop guessing ([0a1b2c3](https://example.test/c/0a1b2c3))
* **jobs:** keep the line whole ([4acd629](https://example.test/c/4acd629))


### Performance

* **output:** fit a frame faster ([1ee6acd](https://example.test/c/1ee6acd))'
fixes_only='## [1.2.4](https://example.test/compare) (2026-01-02)


### Bug Fixes

* stop guessing ([0a1b2c3](https://example.test/c/0a1b2c3))'
release false false "$notes"

run "" 200 post v1.2.3
[ "$rc" -eq 0 ] || fail "no webhook: exited $rc: $log"
[ ! -e "$work/args" ] || fail "no webhook: called Discord"
echo "ok: no webhook set -> skips"

run "https://example.test/sekrit" 200 post v1.2.3
[ "$rc" -ne 0 ] || fail "wrong address: should have failed"
[ ! -e "$work/args" ] || fail "wrong address: called it"
echo "ok: an address that isn't a Discord webhook -> refused"

run "$hook" 200 post v1.2.3 --features
[ "$rc" -ne 0 ] || fail "unknown option: should have failed"
[ ! -e "$work/args" ] || fail "unknown option: called Discord"
echo "ok: an unknown option -> refused"

run "$hook" 200 post v1.2.3
[ "$rc" -eq 0 ] || fail "post: exited $rc: $log"
grep -qxF "url = \"$hook?wait=true\"" "$work/stdin" || fail "post: wrong address"
[ "$(jq -r '.embeds[0].title' "$work/sent.json")" = "benchhud intake v1.2.3" ] || fail "post: wrong title"
[ "$(jq -c .allowed_mentions "$work/sent.json")" = '{"parse":[]}' ] || fail "post: could ping people"
want='**Features**
• show @everyone a "bigger" window ([#5](https://example.test/5))

**Bug Fixes**
• stop guessing
• keep the line whole

**Performance**
• fit a frame faster

[Download it](https://example.test/v1.2.3)'
got="$(description)"
[ "$got" = "$want" ] || fail "post: wrong text: $got"
echo "ok: a release -> title, tidy notes and link, no pings"

run "$hook" 200 post v1.2.3 --features-only
[ "$rc" -eq 0 ] || fail "features only: exited $rc: $log"
want='**Features**
• show @everyone a "bigger" window ([#5](https://example.test/5))

Plus 3 fixes and other changes.

[Download it](https://example.test/v1.2.3)'
got="$(description)"
[ "$got" = "$want" ] || fail "features only: wrong text: $got"
echo "ok: --features-only -> just the features, the rest counted"

release false false '### Features

* one thing ([3bd01ce](https://example.test/c/3bd01ce))

### Bug Fixes

* another ([0a1b2c3](https://example.test/c/0a1b2c3))'
run "$hook" 200 post v1.2.3 --features-only
[ "$rc" -eq 0 ] || fail "features only, one more: exited $rc: $log"
grep -qx 'Plus one fix or other change.' <<<"$(description)" || fail "features only, one more: $(description)"
release false false '### Features

* one thing ([3bd01ce](https://example.test/c/3bd01ce))'
run "$hook" 200 post v1.2.3 --features-only
[ "$rc" -eq 0 ] || fail "features only, nothing more: exited $rc: $log"
! grep -q Plus <<<"$(description)" || fail "features only, nothing more: $(description)"
echo "ok: --features-only -> counts one change, or none, in plain words"

release false false '### Features

* **ui:** one thing ([3bd01ce](https://example.test/c/3bd01ce))
* **ui:** one thing ([a34ed3a](https://example.test/c/a34ed3a))

### Bug Fixes

* another ([0a1b2c3](https://example.test/c/0a1b2c3))
* another ([77f5d7f](https://example.test/c/77f5d7f))'
run "$hook" 200 post v1.2.3 --features-only
[ "$rc" -eq 0 ] || fail "repeated lines: exited $rc: $log"
want='**Features**
• one thing

Plus one fix or other change.

[Download it](https://example.test/v1.2.3)'
got="$(description)"
[ "$got" = "$want" ] || fail "repeated lines: wrong text: $got"
echo "ok: a change listed twice with two commits -> shown and counted once"

# release-please lists a breaking change first with no commit link, then again
# under its type with one.
release false false '## [2.0.0](https://example.test/compare) (2026-01-03)


### ⚠ BREAKING CHANGES

* **deps:** update octokit to v20 ([#9](https://example.test/9))

### Features

* **deps:** update octokit to v20 ([#9](https://example.test/9)) ([9f3b669](https://example.test/c/9f3b669))
* **ui:** a new panel ([3bd01ce](https://example.test/c/3bd01ce))

### Bug Fixes

* stop guessing ([0a1b2c3](https://example.test/c/0a1b2c3))'
run "$hook" 200 post v2.0.0 --features-only
[ "$rc" -eq 0 ] || fail "breaking: exited $rc: $log"
want='**⚠ BREAKING CHANGES**
• update octokit to v20 ([#9](https://example.test/9))

**Features**
• a new panel

Plus one fix or other change.

[Download it](https://example.test/v1.2.3)'
got="$(description)"
[ "$got" = "$want" ] || fail "breaking: wrong text: $got"
release false false '### ⚠ BREAKING CHANGES

* stop guessing

### Bug Fixes

* stop guessing ([0a1b2c3](https://example.test/c/0a1b2c3))'
run "$hook" 200 post v2.0.0 --features-only
[ "$rc" -eq 0 ] || fail "breaking fix: exited $rc: $log"
want='**⚠ BREAKING CHANGES**
• stop guessing

[Download it](https://example.test/v1.2.3)'
got="$(description)"
[ "$got" = "$want" ] || fail "breaking fix: wrong text: $got"
echo "ok: a breaking change -> shown once, under BREAKING CHANGES, even with no feature"

release false false "$fixes_only"
run "$hook" 200 post v1.2.4 --features-only
[ "$rc" -eq 0 ] || fail "fixes only: exited $rc: $log"
[ ! -e "$work/args" ] || fail "fixes only: announced it"
grep -q "no new features" <<<"$log" || fail "fixes only: didn't say why: $log"
run "$hook" 200 post v1.2.4
[ "$rc" -eq 0 ] && [ -e "$work/sent.json" ] || fail "fixes only, every release: not announced: $log"
echo "ok: a fix-only release -> skipped with --features-only, announced without"

release false false "$(echo '### Features'; for i in $(seq 200); do echo "* change number $i"; done)"
for flag in "" --features-only; do
  # shellcheck disable=SC2086 # empty on purpose
  run "$hook" 200 post v1.2.3 $flag
  [ "$rc" -eq 0 ] || fail "long notes $flag: exited $rc: $log"
  [ "$(jq '.embeds[0].description | length' "$work/sent.json")" -lt 4096 ] || fail "long notes $flag: over Discord's limit"
  jq -e '.embeds[0].description | endswith("…\n\n[Download it](https://example.test/v1.2.3)")' "$work/sent.json" > /dev/null ||
    fail "long notes $flag: lost the link"
done
echo "ok: very long notes -> cut, link kept"

# Far more than a pipe holds: the cut has to read to the end, or the steps
# before it die writing to a closed pipe and pipefail fails the job.
release false false "$(echo '### Features'; for i in $(seq 20000); do echo "* a change with a long enough line to fill the pipe, number $i"; done)"
run "$hook" 200 post v1.2.3 --features-only
[ "$rc" -eq 0 ] || fail "huge notes: exited $rc: $log"
jq -e '.embeds[0].description | endswith("…\n\n[Download it](https://example.test/v1.2.3)")' "$work/sent.json" > /dev/null ||
  fail "huge notes: lost the link"
echo "ok: notes bigger than a pipe -> cut, no broken pipe"

for kind in "true false" "false true"; do
  # shellcheck disable=SC2086 # two words on purpose
  release $kind "$notes"
  run "$hook" 200 post v1.2.3
  [ "$rc" -eq 0 ] || fail "draft/pre-release: exited $rc: $log"
  [ ! -e "$work/args" ] || fail "draft/pre-release: announced it"
done
echo "ok: a draft or a pre-release -> not announced"

release false false "$notes"
run "$hook" 404 post v1.2.3
[ "$rc" -ne 0 ] || fail "refused: should have failed"
grep -q "HTTP 404): Unknown Webhook" <<<"$log" || fail "refused: unexpected error: $log"
echo "ok: Discord refuses -> fails and says why"

run "$hook" timeout post v1.2.3
[ "$rc" -ne 0 ] || fail "timeout: should have failed"
[ "$(wc -l < "$work/args")" -eq 1 ] || fail "timeout: tried again"
grep -q "Look in the channel" <<<"$log" || fail "timeout: unexpected error: $log"
echo "ok: Discord doesn't answer -> fails, no second try"

run "$hook" 200 check
[ "$rc" -eq 0 ] || fail "check: exited $rc: $log"
[ ! -e "$work/sent.json" ] || fail "check: posted something"
[ ! -e "$work/gh" ] || fail "check: read a release"
run "$hook" 404 check
[ "$rc" -ne 0 ] || fail "check, dead webhook: should have failed"
echo "ok: check -> says if the webhook works, posts nothing"

echo "All Discord announcement checks passed."
