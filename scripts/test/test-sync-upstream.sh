#!/usr/bin/env bash
set -Eeuo pipefail

script="$(cd "$(dirname "$0")/.." && pwd)/sync-upstream.sh"
test_root="$(mktemp -d)"
trap 'rm -rf "$test_root"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_NOSYSTEM=1
export XDG_CONFIG_HOME="$test_root/config"

git init -q --bare "$test_root/upstream.git"
git init -q --bare "$test_root/origin.git"
git init -q --initial-branch=master "$test_root/source"
git init -q --initial-branch=master "$test_root/fork"
git -C "$test_root/source" config user.name "Test"
git -C "$test_root/source" config user.email "test@example.invalid"
git -C "$test_root/source" config commit.gpgsign false

printf 'base\n' >"$test_root/source/README"
git -C "$test_root/source" add README
stale_timestamp=$(( $(date +%s) - 120 ))
GIT_AUTHOR_DATE="@${stale_timestamp} +0000" GIT_COMMITTER_DATE="@${stale_timestamp} +0000" \
git -C "$test_root/source" commit -q -m 'upstream base'
base="$(git -C "$test_root/source" rev-parse HEAD)"
git -C "$test_root/source" branch -M master
git -C "$test_root/source" remote add origin "$test_root/upstream.git"
git -C "$test_root/source" push -q origin master

git -C "$test_root/fork" fetch -q "$test_root/upstream.git" master
git -C "$test_root/fork" reset -q --hard FETCH_HEAD
git -C "$test_root/fork" remote add upstream "$test_root/upstream.git"
git -C "$test_root/fork" config user.name "Test"
git -C "$test_root/fork" config user.email "test@example.invalid"
git -C "$test_root/fork" config commit.gpgsign false
mkdir -p "$test_root/fork/.github"
printf '%s\n' "$base" >"$test_root/fork/.github/upstream-sync-base"
git -C "$test_root/fork" add .github/upstream-sync-base
git -C "$test_root/fork" commit -q -m 'ci: set sync baseline'
git -C "$test_root/fork" update-ref -d refs/remotes/upstream/master
git -C "$test_root/fork" remote add origin "$test_root/origin.git"
git -C "$test_root/fork" push -q origin master

git -C "$test_root/source" remote set-url origin "$test_root/upstream.git"
printf 'fresh\n' >"$test_root/source/README"
git -C "$test_root/source" add README
GIT_AUTHOR_DATE='2026-11-29T00:00:00Z' GIT_COMMITTER_DATE='2026-11-29T00:00:00Z' \
  git -C "$test_root/source" commit -q -m 'upstream update'
git -C "$test_root/source" push -q origin master
upstream_head="$(git -C "$test_root/source" rev-parse HEAD)"

run_sync() {
  set +e
  output="$(cd "$test_root/fork" && env "$@" "$script" 2>&1)"
  status=$?
  set -e
}

expect_failure() {
  printf '%s\n' "$output" >&2
  [ "$status" -ne 0 ]
  printf '%s\n' "$output" | grep -Fq '上游 HEAD 已'
  [ "$(git -C "$test_root/fork" rev-parse HEAD)" = "$start_head" ]
  [ "$(cat "$test_root/fork/.github/upstream-sync-base")" = "$base" ]
  git -C "$test_root/fork" diff --quiet
  git -C "$test_root/fork" diff --cached --quiet
}

start_head="$(git -C "$test_root/fork" rev-parse HEAD)"
git -C "$test_root/source" reset -q --hard "$base"
git -C "$test_root/source" push -q --force origin master
run_sync SKIP_STALE_CHECK=0 STALE_AFTER_SECONDS=60
expect_failure

git -C "$test_root/source" reset -q --hard "$upstream_head"
git -C "$test_root/source" push -q --force origin master
start_head="$(git -C "$test_root/fork" rev-parse HEAD)"
run_sync SKIP_STALE_CHECK=0 STALE_AFTER_SECONDS=1
[ "$status" -eq 0 ]
printf '%s\n' "$output" | grep -Fq '个待同步提交，继续同步'
[ "$(cat "$test_root/fork/.github/upstream-sync-base")" = "$upstream_head" ]
git -C "$test_root/fork" merge-base --is-ancestor "$start_head" HEAD
git -C "$test_root/fork" diff --quiet
git -C "$test_root/fork" diff --cached --quiet

printf 'sync-upstream tests passed\n'
