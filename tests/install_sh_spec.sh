#!/bin/sh
# Shell installer spec.
#
# Run with:
#   sh tests/install_sh_spec.sh
#
# Runs install.sh with a temporary home, a fake git, and an init.lua that fakes
# lazy.nvim and Mason. It touches no real config and downloads nothing.

set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/mimic-spec.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

unset NVIM_APPNAME
export HOME="$WORK/home" XDG_CONFIG_HOME="$WORK/home/config" XDG_DATA_HOME="$WORK/home/data"
export XDG_STATE_HOME="$WORK/home/state" XDG_CACHE_HOME="$WORK/home/cache" TMPDIR="$WORK/tmp"
export MIMIC_ROOT="$ROOT" PATH="$WORK/bin:$PATH"
CONFIG="$XDG_CONFIG_HOME/nvim"
SPEC="$CONFIG/lua/plugins/mimic.lua"
OUT=""

fail() {
  printf 'FAIL: %s\n--- output\n%s\n' "$1" "$OUT" >&2
  exit 1
}

# run EXPECTED_STATUS args...
run() {
  want=$1
  shift
  status=0
  OUT=$(sh "$ROOT/install.sh" "$@" 2>&1) || status=$?
  [ "$status" -eq "$want" ] || fail "install.sh $*: expected exit $want, got $status"
}

has() {
  case "$OUT" in
    *"$1"*) ;;
    *) fail "output should contain: $1" ;;
  esac
}

no_leftovers() {
  [ -z "$(ls -A "$WORK/tmp")" ] || fail "the scratch directory should be removed"
}

# A lazy.nvim config whose lazy.nvim and Mason are fakes.
reset() {
  rm -rf "${WORK:?}/home" "${WORK:?}/tmp" "${WORK:?}/bin"
  mkdir -p "$CONFIG/lua/plugins" "$WORK/tmp" "$WORK/bin" "$HOME/mason/lua/mason"
  : > "$HOME/mason/lua/mason/init.lua"

  # git clone ... URL DIR
  cat > "$WORK/bin/git" <<'EOF'
#!/bin/sh
for dir in "$@"; do :; done
mkdir -p "$dir"
EOF
  chmod +x "$WORK/bin/git"

  cat > "$CONFIG/init.lua" <<'EOF'
-- require("lazy")
vim.opt.runtimepath:prepend(vim.env.MIMIC_ROOT)
package.preload["lazy"] = function()
  return {
    sync = function()
      vim.uv.sleep(tonumber(vim.env.FAKE_SYNC_MS or 0))
    end,
  }
end
package.preload["lazy.core.config"] = function()
  return { plugins = { ["mimic.nvim"] = { _ = { installed = true } } } }
end
if vim.env.FAKE_NO_MASON then
  return
end
vim.opt.runtimepath:append(vim.env.HOME .. "/mason")
package.preload["mason"] = function()
  return { has_setup = true }
end
package.preload["mason-registry"] = function()
  return {
    refresh = function(callback)
      callback(true)
    end,
    has_package = function()
      return true
    end,
    is_installed = function()
      return false
    end,
    get_package = function(name)
      return {
        install = function(_, _, callback)
          vim.schedule(function()
            callback(name ~= vim.env.FAKE_FAIL, "boom")
          end)
        end,
      }
    end,
  }
end
EOF
}

# Flags ----------------------------------------------------------------------

reset
run 0 --help
has "--tools-only"
run 1 --bogus
has "unknown flag: --bogus"
run 1 --demo --tools-only
has "cannot be combined"

# Plugin install -------------------------------------------------------------

rm "$CONFIG/init.lua"
run 1
has "init.lua not found"
has "NVIM_APPNAME=nvim"
run 1 --tools-only
has "init.lua not found"

reset
echo 'vim.g.x = 1' > "$CONFIG/init.lua"
run 0
has "Paste the spec below"
[ ! -e "$SPEC" ] || fail "a non-lazy config must not get a spec"

reset
run 0
has "mimic.nvim is installed."
grep -q '"Shishir-Kc/mimic.nvim"' "$SPEC" || fail "the spec should be written"
no_leftovers

echo '-- mine' > "$SPEC"
run 1
has "already exists"
[ "$(cat "$SPEC")" = "-- mine" ] || fail "an existing spec must be kept"
run 0 --force
grep -q '"Shishir-Kc/mimic.nvim"' "$SPEC" || fail "--force should overwrite the spec"

# Language tools -------------------------------------------------------------

# Hide any real language tools: only what install.sh itself needs is on PATH.
for tool in sh nvim mktemp rm cat grep sed head cut mkdir; do
  ln -s "$(command -v "$tool")" "$WORK/bin/$tool"
done
FULL_PATH=$PATH
PATH="$WORK/bin"

run 0 --tools-only=java
has "installed: google-java-format"
has "requires nvim-jdtls"

FAKE_FAIL=google-java-format
export FAKE_FAIL
run 1 --tools-only=java
has "boom"
has "some language tools were not installed"
unset FAKE_FAIL

run 1 --tools-only=cobol
has "unknown language 'cobol'"

FAKE_NO_MASON=1
export FAKE_NO_MASON
run 1 --tools-only=java
has "mason.nvim could not be loaded"
unset FAKE_NO_MASON
PATH=$FULL_PATH

# Demo -----------------------------------------------------------------------

reset
run 0 --demo
has "Demo config ready"
[ -f "$XDG_CONFIG_HOME/mimic-demo/init.lua" ] || fail "the demo config should exist"
[ -d "$XDG_DATA_HOME/mimic-demo/lazy/mimic.nvim" ] || fail "the demo plugins should be cloned"
[ ! -e "$SPEC" ] || fail "the demo must not touch the real config"
run 1 --demo
has "already exists"

# Signals --------------------------------------------------------------------

reset
FAKE_SYNC_MS=1500
export FAKE_SYNC_MS
sh "$ROOT/install.sh" --tools > "$WORK/signal.log" 2>&1 &
pid=$!
tries=0
until grep -q Syncing "$WORK/signal.log"; do
  tries=$((tries + 1))
  [ "$tries" -lt 100 ] || fail "the sync never started"
  sleep 0.1
done
kill -TERM "$pid"
status=0
wait "$pid" || status=$?
OUT=$(cat "$WORK/signal.log")
[ "$status" -eq 143 ] || fail "TERM should stop the installer with 143, got $status"
case "$OUT" in
  *"Next steps"* | *"Installing language tools"*) fail "nothing may run after TERM" ;;
esac
no_leftovers

echo "mimic install.sh spec: ok"
