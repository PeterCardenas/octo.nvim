--- A recording stand-in for gh and curl, so that account selection can be tested end to end
--- without credentials or network access.
---
--- Accounts are named "login@host"; "active@host" means gh was started without a token override.
local config = require "octo.config"

---@class FakeGhAccount
---@field host string
---@field login string
---@field active boolean

---@class FakeGh
---@field dir string
---@field original { gh_cmd: string, gh_env: table, timeout: number, github_hostname: string }
local M = {}

local gh_script = [=[#!/bin/sh
dir="$(dirname "$0")"
host="${GH_HOST:-github.com}"
previous=""
for argument in "$@"; do
  if [ "$previous" = "--hostname" ]; then host="$argument"; fi
  previous="$argument"
done
case "$host" in
  github.com|*.ghe.com) token="${GH_TOKEN:-$GITHUB_TOKEN}" ;;
  *) token="${GH_ENTERPRISE_TOKEN:-$GITHUB_ENTERPRISE_TOKEN}" ;;
esac
account="active@$host"
if [ -n "$token" ]; then account="${token#token-}"; fi
line="$(printf '%s' "$*" | tr '\n' ' ')"
printf 'gh\t%s\t%s\n' "$account" "$line" >> "$dir/log"

unsupported() { echo "unknown flag: $1" >&2; exit 1; }
case "$line" in
  "auth status"*)
    case "$line" in *--no-refresh*) [ -e "$dir/without-no-refresh" ] && unsupported --no-refresh ;; esac
    case "$line" in *--json*) [ -e "$dir/without-json" ] && unsupported --json; cat "$dir/status.json"; exit 0 ;; esac
    cat "$dir/status.txt" >&2; exit 0 ;;
  "auth token --hostname"*"--user"*)
    # A gh that let the environment win here would hand out one token for every account.
    if [ -n "$token" ]; then echo "$token"; exit 0; fi
    case "$line" in *--no-refresh*) [ -e "$dir/without-no-refresh" ] && unsupported --no-refresh ;; esac
    echo "token-$6@$4"; exit 0 ;;
  "auth token"*) if [ -n "$token" ]; then echo "$token"; else echo "token-active@$host"; fi; exit 0 ;;
esac

respond() {
  answer="$(cat "$dir/$1/$account" 2>/dev/null | grep "^$2 " | tail -n 1 | cut -d ' ' -f 2)"
  if [ -z "$answer" ]; then answer="$(cat "$dir/$1/default")"; fi
}
case "$line" in
  "api --method GET "*" --include --silent "*)
    sleep 0.05
    respond probe "$4"
    case "$answer" in
      200) printf 'HTTP/2.0 200 OK\r\n\r\n'; exit 0 ;;
      403) printf 'HTTP/2.0 403 Forbidden\r\nX-Ratelimit-Remaining: 12\r\n\r\n'; echo "gh: Forbidden (HTTP 403)" >&2 ;;
      limited) printf 'HTTP/2.0 403 Forbidden\r\nX-Ratelimit-Remaining: 0\r\n\r\n'
        echo "gh: API rate limit exceeded (HTTP 403)" >&2 ;;
      offline) echo "error connecting to api.github.com" >&2 ;;
      hang) exec sleep 5 ;;
      *) printf 'HTTP/2.0 %s Error\r\n\r\n' "$answer"; echo "gh: Error (HTTP $answer)" >&2 ;;
    esac
    exit 1 ;;
esac
respond real any
case "$answer" in
  ok) printf '{"data":{"account":"%s"}}\n' "$account"; exit 0 ;;
  binary) printf 'PK\000\r\n\n\377\n'; exit 0 ;;
  denied) printf '{"data":{"repository":null},"errors":[{"type":"NOT_FOUND","path":["repository"],"message":"m"}]}'
    echo "gh: Could not resolve to a Repository with the name 'o/r'." >&2 ;;
  no-issue) printf '{"data":{"repository":{"issue":null}},"errors":[{"type":"NOT_FOUND","path":["repository","issue"]}]}'
    echo "gh: Could not resolve to an Issue with the number of 1." >&2 ;;
  limited) echo "gh: API rate limit exceeded (HTTP 403)" >&2 ;;
esac
exit 1
]=]

local curl_script = [=[#!/bin/sh
dir="$(dirname "$0")"
input="$(cat)"
token="$(printf '%s\n' "$input" | sed -n 's/^header = "Authorization: Bearer \(.*\)"$/\1/p')"
url="$(printf '%s\n' "$input" | sed -n 's/^url = "\(.*\)"$/\1/p')"
printf 'curl\t%s\t%s %s\n' "${token#token-}" "$*" "$url" >> "$dir/log"
if [ -e "$dir/curl-fails" ]; then exit 7; fi
printf '{"data":{"account":"curl:%s"}}' "${token#token-}"
]=]

---@param path string
---@param content string
local function write(path, content)
  vim.fn.writefile(vim.split(content, "\n", { plain = true }), path)
end

---@param accounts FakeGhAccount[]
---@return FakeGh
function M.install(accounts)
  local dir = vim.fn.tempname()
  vim.fn.mkdir(dir .. "/probe", "p")
  vim.fn.mkdir(dir .. "/real", "p")
  write(dir .. "/gh", gh_script)
  write(dir .. "/curl", curl_script)
  vim.fn.setfperm(dir .. "/gh", "rwx------")
  vim.fn.setfperm(dir .. "/curl", "rwx------")
  write(dir .. "/log", "")
  write(dir .. "/hosts.yml", "initial")
  write(dir .. "/probe/default", "404")
  write(dir .. "/real/default", "ok")
  local fake = setmetatable({
    dir = dir,
    original = {
      gh_cmd = config.values.gh_cmd,
      gh_env = config.values.gh_env,
      timeout = config.values.timeout,
      github_hostname = config.values.github_hostname,
    },
  }, { __index = M })
  fake:set_accounts(accounts)
  config.values.gh_cmd = dir .. "/gh"
  config.values.github_hostname = "github.com"
  fake:set_env {}
  return fake
end

---@param accounts FakeGhAccount[]
function M:set_accounts(accounts)
  local hosts = {} ---@type table<string, FakeGhAccount[]>
  local lines = {} ---@type string[]
  for _, account in ipairs(accounts) do
    hosts[account.host] = hosts[account.host] or {}
    table.insert(hosts[account.host], { host = account.host, login = account.login, active = account.active })
    vim.list_extend(lines, {
      account.host,
      string.format("  ✓ Logged in to %s account %s (keyring)", account.host, account.login),
      "  - Active account: " .. tostring(account.active),
    })
  end
  write(self.dir .. "/status.json", vim.json.encode { hosts = next(hosts) and hosts or vim.empty_dict() })
  write(self.dir .. "/status.txt", table.concat(lines, "\n"))
end

---@param env table<string, string>
function M:set_env(env)
  config.values.gh_env = vim.tbl_extend("force", {
    GH_CONFIG_DIR = self.dir,
    PATH = self.dir .. ":" .. vim.env.PATH,
    GITHUB_TOKEN = "",
  }, env)
end

---@param account string
---@param endpoint string e.g. "repos/owner/name"
---@param answer string an HTTP status, "limited", "offline" or "hang"
function M:set_probe(account, endpoint, answer)
  local path = self.dir .. "/probe/" .. account
  local lines = vim.fn.filereadable(path) == 1 and vim.fn.readfile(path) or {}
  lines[#lines + 1] = endpoint .. " " .. answer
  vim.fn.writefile(lines, path)
end

---@param account string
---@param answer string "ok", "binary", "denied", "no-issue" or "limited"
function M:set_real(account, answer)
  write(self.dir .. "/real/" .. account, "any " .. answer)
end

---@param feature "json"|"no-refresh"
function M:remove_feature(feature)
  write(self.dir .. "/without-" .. feature, "")
end

function M:break_curl()
  write(self.dir .. "/curl-fails", "")
end

---Pretend gh rewrote its hosts file, as `gh auth switch` does.
---@param content string
function M:rewrite_hosts_file(content)
  write(self.dir .. "/hosts.yml", content)
end

---@class FakeCall
---@field program "gh"|"curl"
---@field account string
---@field args string

---@return FakeCall[]
function M:calls()
  local calls = {} ---@type FakeCall[]
  for _, line in ipairs(vim.fn.readfile(self.dir .. "/log")) do
    local program, account, args = line:match "^(%S+)\t(%S+)\t(.*)$"
    if program then
      calls[#calls + 1] = { program = program, account = account, args = args }
    end
  end
  return calls
end

function M:clear_calls()
  write(self.dir .. "/log", "")
end

---@return string[] "account endpoint" of each access check
function M:probes()
  local probes = {} ---@type string[]
  for _, call in ipairs(self:calls()) do
    local endpoint = call.args:match "^api %-%-method GET (%S+) %-%-include %-%-silent"
    if endpoint then
      probes[#probes + 1] = call.account .. " " .. endpoint
    end
  end
  return probes
end

---@return FakeCall[] requests other than account discovery, token lookup and access checks
function M:requests()
  ---@param call FakeCall
  return vim.tbl_filter(function(call)
    return not call.args:match "^auth " and not call.args:match " %-%-include %-%-silent"
  end, self:calls())
end

---@return string[]
function M:request_accounts()
  local accounts = {} ---@type string[]
  for _, call in ipairs(self:requests()) do
    accounts[#accounts + 1] = call.account
  end
  return accounts
end

function M:uninstall()
  config.values.gh_cmd = self.original.gh_cmd
  config.values.gh_env = self.original.gh_env
  config.values.timeout = self.original.timeout
  config.values.github_hostname = self.original.github_hostname
  vim.fn.delete(self.dir, "rf")
end

return M
