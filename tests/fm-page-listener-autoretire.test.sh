#!/usr/bin/env bash
# Decision page listeners retire when their bound questions settle.
set -u

# shellcheck source=tests/lib.sh
# shellcheck disable=SC1091
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

TMP_ROOT=$(fm_test_tmproot fm-page-listener-autoretire)
TASKS_AXI_BIN=$(command -v tasks-axi || true)
command -v jq >/dev/null 2>&1 || { echo "skip: jq not found"; exit 0; }
[ -n "$TASKS_AXI_BIN" ] || { echo "skip: tasks-axi not found"; exit 0; }

make_home() {  # <name>
  local home="$TMP_ROOT/$1"
  mkdir -p "$home/data" "$home/state" "$home/config"
  fm_test_tasks_toml "$home/.tasks.toml"
  cat > "$home/data/backlog.md" <<'EOF'
## In flight

## Queued

## Done
EOF
  fm_test_track_procevent_home "$home" "$home/claims"
  printf '%s\n' "$home"
}

hold() {  # <home> <args...>
  local home=$1
  shift
  FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    REAL_TASKS_AXI="$TASKS_AXI_BIN" "$ROOT/bin/fm-captain-hold.sh" "$@"
}

pe() {  # <home> <args...>
  local home=$1
  shift
  FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROCEVENT_CLAIM_ROOT="$home/claims" REAL_TASKS_AXI="$TASKS_AXI_BIN" \
    "$ROOT/bin/fm-procevent.sh" "$@"
}

tasks() {  # <home> <args...>
  local home=$1
  shift
  (cd "$home" && tasks-axi "$@")
}

payload() {  # <path> <key>...
  local path=$1 key separator=''
  shift
  printf '{"schema":"fm-decision-page.v1","title":"Fixture","questions":[' > "$path"
  for key in "$@"; do
    printf '%s' "$separator" >> "$path"
    separator=,
    printf '{"key":"%s","title":"%s","options":[{"value":"yes","label":"Yes"}]}' \
      "$key" "$key" >> "$path"
  done
  printf ']}\n' >> "$path"
}

arm_page() {  # <home> <source-id> <payload>
  local home=$1 source=$2 data=$3
  pe "$home" register lavish "$source" --one-shot -- /bin/sleep 30 >/dev/null
  hold "$home" bind "$source" >/dev/null
  hold "$home" bind-page "$source" "$data" >/dev/null
}

source_exists() { [ -e "$1/state/procevent/$2.source" ]; }

home=$(make_home chat-answer)
hold "$home" hold call-one --title "Choose fixture route" --reason "Need answer" --repo sample >/dev/null
payload "$home/page.json" call-one
arm_page "$home" page-one "$home/page.json"
printf 'Choose yes.\n' > "$home/answer.txt"
hold "$home" answer call-one --decision-file "$home/answer.txt" >/dev/null
! source_exists "$home" page-one || fail "a chat-recorded answer left its page listener armed"
pass "recording a chat answer retires its bound page listener"

home=$(make_home live-runner-answer)
hold "$home" hold call-one --title "Choose fixture route" --reason "Need answer" --repo sample >/dev/null
payload "$home/page.json" call-one
mkdir -p "$home/adapter-root/bin"
cat > "$home/adapter-root/bin/fm-procevent-lavish.sh" <<'SH'
#!/usr/bin/env bash
# Fixture page channel: the captain answered call-one on the page itself.
case "${1-}" in
  answers) printf 'call-one\tyes\tYes\n' ;;
  answered) exit 0 ;;
  *) exit 1 ;;
esac
SH
chmod +x "$home/adapter-root/bin/fm-procevent-lavish.sh"
pe "$home" register lavish page-one --one-shot -- printf 'captured\n' >/dev/null
hold "$home" bind page-one >/dev/null
hold "$home" bind-page page-one "$home/page.json" >/dev/null
rc=0
out=$(FM_ROOT_OVERRIDE="$home/adapter-root" pe "$home" start page-one 2>&1) || rc=$?
[ "$rc" -eq 0 ] || fail "answering through the page's live runner killed the runner (rc $rc): $out"
case "$out" in *"answers-fed: page-one"*) ;; *) fail "the page answer was not fed through the live runner: $out" ;; esac
tasks "$home" show call-one --full | grep -F "state: done" >/dev/null \
  || fail "the page answer did not close its captain-held task"
[ -e "$home/state/procevent-inbox/page-one.1.result" ] \
  || fail "the page answer was not captured for firstmate's check wake"
source_exists "$home" page-one || fail "the page's own runner retired its listener mid-answer"
FM_ROOT_OVERRIDE="$home/adapter-root" pe "$home" handled page-one 1 >/dev/null || fail "handling the page answer failed after the live-runner answer"
! source_exists "$home" page-one || fail "handling the answered page left its listener armed"
pass "a page answered through its live runner is fed and published, then retired by handled"

home=$(make_home partial-answer)
for key in call-one call-two; do
  hold "$home" hold "$key" --title "$key" --reason "Need answer" --repo sample >/dev/null
done
payload "$home/page.json" call-one call-two
arm_page "$home" page-pair "$home/page.json"
printf 'Choose yes.\n' > "$home/answer.txt"
hold "$home" answer call-one --decision-file "$home/answer.txt" >/dev/null
source_exists "$home" page-pair || fail "answering one of two live questions retired the page"
hold "$home" answer call-two --decision-file "$home/answer.txt" >/dev/null
! source_exists "$home" page-pair || fail "answering the last question left the page armed"
pass "a partial answer keeps the page; the last answer retires it"

home=$(make_home repage)
hold "$home" hold call-one --title "Choose fixture route" --reason "Need answer" --repo sample >/dev/null
payload "$home/page.json" call-one
arm_page "$home" old-page "$home/page.json"
arm_page "$home" new-page "$home/page.json"
! source_exists "$home" old-page || fail "re-paging a live key left its older listener armed"
source_exists "$home" new-page || fail "re-paging retired the new listener"
pass "re-paging transfers the key and retires its older listener"

home=$(make_home partial-repage)
for key in call-one call-two; do
  hold "$home" hold "$key" --title "$key" --reason "Need answer" --repo sample >/dev/null
done
payload "$home/old.json" call-one call-two
payload "$home/new.json" call-one
arm_page "$home" old-page "$home/old.json"
arm_page "$home" new-page "$home/new.json"
source_exists "$home" old-page || fail "re-paging one key retired an older page with another open call"
source_exists "$home" new-page || fail "the new page was not armed after a partial re-page"
jq -e '.keys == ["call-two"]' "$home/state/decision-bindings/old-page.page.json" >/dev/null \
  || fail "the old page still claimed the transferred key"
pass "re-paging one key preserves an older page with another live question"

home=$(make_home reconcile-close)
hold "$home" hold call-one --title "Choose fixture route" --reason "Need answer" --repo sample >/dev/null
payload "$home/page.json" call-one
arm_page "$home" page-one "$home/page.json"
printf 'call-one\n' | hold "$home" reconcile-requests --source-id page-one --source "fixture capture" >/dev/null
printf 'The fixture question became moot.\n' > "$home/evidence.txt"
hold "$home" reconcile close call-one --evidence-file "$home/evidence.txt" >/dev/null
! source_exists "$home" page-one || fail "evidence-backed reconcile close left its page listener armed"
pass "an evidence-backed reconcile close retires its bound page listener"

home=$(make_home sweep)
hold "$home" hold live-call --title "Live question" --reason "Need answer" --repo sample >/dev/null
hold "$home" hold done-call --title "Finished question" --reason "Need answer" --repo sample >/dev/null
printf 'Choose yes.\n' > "$home/answer.txt"
hold "$home" answer done-call --decision-file "$home/answer.txt" >/dev/null
payload "$home/live.json" live-call
payload "$home/done.json" done-call
arm_page "$home" live-page "$home/live.json"
arm_page "$home" done-page "$home/done.json"
pe "$home" register lavish board-source -- /bin/sleep 30 >/dev/null
pe "$home" sweep-pages >/dev/null
source_exists "$home" live-page || fail "the sweep retired a live unanswered page"
source_exists "$home" board-source || fail "the sweep retired the persistent board"
! source_exists "$home" done-page || fail "the sweep left an all-closed page armed"
pass "the sweep retires closed pages and keeps the board and live pages"

home=$(make_home closed-elsewhere)
hold "$home" hold call-one --title "Fixture call" --reason "Need answer" --repo sample >/dev/null
payload "$home/page.json" call-one
arm_page "$home" page-one "$home/page.json"
tasks "$home" "done" call-one --no-prune >/dev/null
pe "$home" sweep-pages >/dev/null
! source_exists "$home" page-one || fail "a held task closed elsewhere left its page listener armed after the sweep"
pass "the heartbeat sweep retires a page whose held task closed elsewhere"

home=$(make_home archived-close)
hold "$home" hold call-one --title "Fixture call" --reason "Need answer" --repo sample >/dev/null
payload "$home/page.json" call-one
arm_page "$home" page-one "$home/page.json"
tasks "$home" "done" call-one --keep 0 >/dev/null
pe "$home" sweep-pages >/dev/null
! source_exists "$home" page-one || fail "a held task closed into the Done archive left its page listener armed"
pass "the sweep recognizes a held task closed into the Done archive"

home=$(make_home stale-bound)
payload "$home/page.json" unknown-call
arm_page "$home" unknown-page "$home/page.json"
jq '.created = 1577836800' "$home/state/decision-bindings/unknown-page.page.json" \
  > "$home/binding.tmp" && mv "$home/binding.tmp" "$home/state/decision-bindings/unknown-page.page.json"
out=$(pe "$home" sweep-pages --older-than-days 7) || fail "the bound-page age sweep failed"
source_exists "$home" unknown-page || fail "an unknown question was retired by the age sweep"
case "$out" in *"stale-page: unknown-page "*) ;; *) fail "the old bound page was not reported: $out" ;; esac
pass "an old bound page with no proven live question is reported, not retired"

home=$(make_home legacy)
hold "$home" hold closed-call --title "Closed fixture" --reason "Need answer" --repo sample >/dev/null
hold "$home" hold live-call --title "Live fixture" --reason "Need answer" --repo sample >/dev/null
printf 'Choose yes.\n' > "$home/answer.txt"
hold "$home" answer closed-call --decision-file "$home/answer.txt" >/dev/null
for key in closed-call live-call unknown-call; do
  mkdir -p "$home/data/$key"
  artifact="$home/data/$key/decision-page.html"
  printf '<script id="decision-page-data" type="application/json">\n{"schema":"fm-decision-page.v1","title":"Fixture","questions":[{"key":"%s"}]}\n</script>\n' \
    "$key" > "$artifact"
  source=$(FM_HOME="$home" "$ROOT/bin/fm-procevent-lavish.sh" source-id "$artifact")
  if [ "$key" = closed-call ]; then
    pe "$home" register lavish "$source" -- "$artifact" >/dev/null
  else
    pe "$home" register lavish "$source" --one-shot -- "$artifact" >/dev/null
  fi
  printf '%s\n' "$source" > "$home/$key.source-id"
  touch -t 202001010000 "$home/state/procevent/$source.source"
done
out=$(pe "$home" sweep-pages --older-than-days 7) || fail "legacy page sweep failed"
closed_source=$(cat "$home/closed-call.source-id")
live_source=$(cat "$home/live-call.source-id")
unknown_source=$(cat "$home/unknown-call.source-id")
! source_exists "$home" "$closed_source" || fail "a legacy page with every task closed stayed armed"
source_exists "$home" "$live_source" || fail "a legacy page with a live question was retired"
source_exists "$home" "$unknown_source" || fail "a legacy page with an unknown question was retired"
case "$out" in *"stale-page: $unknown_source "*) ;; *) fail "the sweep did not report an old page without a live question: $out" ;; esac
case "$out" in *"stale-page: $live_source "*) fail "the sweep reported a page with a live question" ;; esac
pass "legacy pages require closed task proof; old unknown pages are reported"

age_binding() {  # <home> <source-id>
  local binding="$1/state/decision-bindings/$2.page.json"
  jq '.created = 1577836800' "$binding" > "$1/binding.tmp" && mv "$1/binding.tmp" "$binding"
}

sweep_rows() {  # <home>; count queued page-listener-sweep check wakes
  awk -F '\t' '$3 == "check" && $4 == "page-listener-sweep" { n++ } END { print n + 0 }' \
    "$1/state/.wake-queue" 2>/dev/null || printf '0\n'
}

home=$(make_home sweep-report-once)
mkdir -p "$home/config"
payload "$home/first.json" first-unknown
payload "$home/second.json" second-unknown
arm_page "$home" first-page "$home/first.json"
age_binding "$home" first-page
(
  export FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_CONFIG_OVERRIDE="$home/config" FM_PROCEVENT_CLAIM_ROOT="$home/claims" \
    REAL_TASKS_AXI="$TASKS_AXI_BIN"
  # shellcheck source=bin/fm-watch.sh
  . "$ROOT/bin/fm-watch.sh"
  page_sweep_tick || fail "the first heartbeat sweep failed"
  case "$PAGE_SWEEP_REPORT" in *first-page*) ;; *) fail "a newly stale page did not wake firstmate: $PAGE_SWEEP_REPORT" ;; esac
  [ "$(sweep_rows "$home")" = 1 ] || fail "a newly stale page did not queue exactly one sweep report"
  : > "$home/state/.wake-queue"
  page_sweep_tick || fail "the repeat heartbeat sweep failed"
  [ -z "$PAGE_SWEEP_REPORT" ] || fail "an already reported stale page woke firstmate again: $PAGE_SWEEP_REPORT"
  [ "$(sweep_rows "$home")" = 0 ] || fail "an already reported stale page was queued again after acknowledgement"
  arm_page "$home" second-page "$home/second.json"
  age_binding "$home" second-page
  page_sweep_tick || fail "the heartbeat sweep after a second stale page failed"
  case "$PAGE_SWEEP_REPORT" in
    *second-page*) ;;
    *) fail "a second stale page did not wake firstmate: $PAGE_SWEEP_REPORT" ;;
  esac
  case "$PAGE_SWEEP_REPORT" in *first-page*) fail "the new report repeated an already reported page" ;; esac
  [ "$(sweep_rows "$home")" = 1 ] || fail "the second stale page did not queue exactly one report"
) || exit 1
pass "the heartbeat sweep reports each stale page once and stays quiet on repeats"
