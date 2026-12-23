---@diagnostic disable
local classify = require("octo.gh.classify").classify
local request_scope = require "octo.gh.request_scope"

local function graphql(query, ...)
  return { "api", "graphql", "-f", "query=" .. query, ... }
end

describe("gh request classification:", function()
  local reads = {
    ["anonymous shorthand query"] = graphql "{ viewer { login } }",
    ["anonymous query"] = graphql "query { viewer { login } }",
    ["named query with variables and directives"] = graphql [[
      query Named($id: ID! = "mutation { x }", $list: [Int!]! = [1, 2]) @live(if: true) {
        node(id: $id) @include(if: true) { ... on Issue @skip(if: false) { id } }
      }
    ]],
    ["mutation only in a comment"] = graphql "# mutation { a }\nquery { viewer { login } } # mutation { b }",
    ["mutation only in strings"] = graphql [[{ search(query: "} mutation { x }", type: ISSUE) { issueCount } }]],
    ["mutation only in a block string"] = graphql '{ a(b: """ \\""" } mutation { x } """) }',
    ["leading fragment"] = graphql "fragment F on User { login } query { viewer { ...F } }",
    ["several queries"] = graphql "query A { viewer { login } } query B { viewer { id } }",
    ["fields named like operations"] = graphql "query mutation { mutation: viewer { subscription } }",
    ["byte order mark and commas"] = graphql "\239\187\191,query,{ viewer { login, id } }",
    ["query from a typed field"] = { "api", "graphql", "-F", "query={ viewer { login } }" },
    ["absolute GraphQL URL"] = { "api", "https://api.github.com/graphql", "--raw-field=query={ viewer { login } }" },
    ["explicit GET"] = { "api", "--method", "GET", "/repos/o/r" },
    ["GET after the endpoint"] = { "api", "/repos/o/r", "-X", "GET" },
    ["attached GET"] = { "api", "/repos/o/r", "-XGET" },
    ["GET in a shorthand group"] = { "api", "-iX=GET", "repos/o/r" },
    ["GET with fields"] = { "api", "--method=GET", "/notifications", "-F", "all=true", "-f", "since=x" },
    ["GET on a repository named graphql"] = { "api", "--method", "GET", "repos/o/graphql" },
    ["HEAD"] = { "api", "-X", "HEAD", "/repos/o/r" },
    ["paginate and slurp"] = { "api", "--method", "GET", "/repos/o/r/pulls", "--paginate", "--slurp" },
    ["pr view"] = { "pr", "view", 1, "--json", "id" },
    ["gh version"] = { "--version" },
  }
  for name, args in pairs(reads) do
    it("proves a read: " .. name, function()
      local result = classify(args)
      assert.are.same({ name, "read" }, { name, result.kind, result.kind ~= "read" and result.reason or nil })
    end)
  end

  local mutations = {
    ["anonymous mutation"] = graphql "mutation { addStar(input: {}) { clientMutationId } }",
    ["mutation after a query"] = graphql "query A { viewer { login } } mutation B { x }",
    ["mutation after a leading fragment"] = graphql "fragment F on User { login } mutation { x { ...F } }",
    ["mutation behind a comment"] = graphql "# query { viewer }\nmutation { x }",
    ["mutation after a comment ended by a carriage return"] = graphql "{ a } # comment\rmutation { x }",
    ["subscription"] = graphql "subscription { x }",
    ["unterminated string"] = graphql '{ a(b: "x) }',
    ["unterminated block string"] = graphql '{ a(b: """x) }',
    ["unbalanced braces"] = graphql "query { viewer { login }",
    ["text after the document"] = graphql "{ viewer { login } } }",
    ["empty selection"] = graphql "{ }",
    ["fragments only"] = graphql "fragment F on User { login }",
    ["schema definition"] = graphql "type Query { a: Int }",
    ["unknown keyword"] = graphql "querry { viewer { login } }",
    ["unformatted template"] = graphql "query { viewer { login %s } }",
    ["empty query"] = graphql "",
    ["missing query"] = { "api", "graphql", "-f", "owner=o" },
    ["query read from a file"] = { "api", "graphql", "-F", "query=@query.graphql" },
    ["query from standard input"] = { "api", "graphql", "--input", "-" },
    ["a second query that mutates"] = graphql("{ viewer { login } }", "-f", "query=mutation { x }"),
    ["nested query field"] = graphql("{ viewer { login } }", "-f", "query[x]=mutation { x }"),
    ["GraphQL with another method"] = graphql("{ viewer { login } }", "-X", "PUT"),
    ["methodless request"] = { "api", "/notifications" },
    ["methodless request with fields"] = { "api", "/repos/o/r/issues", "-f", "title=t" },
    ["POST"] = { "api", "--method", "POST", "/repos/o/r/issues" },
    ["lower-case method"] = { "api", "--method", "get", "/repos/o/r" },
    ["last method wins"] = { "api", "--method", "GET", "/repos/o/r", "-X", "DELETE" },
    ["attached DELETE after GET"] = { "api", "--method", "GET", "/repos/o/r", "-iXDELETE" },
    ["GET with a body"] = { "api", "--method", "GET", "/repos/o/r", "--input", "body.json" },
    ["method override header"] = { "api", "--method", "GET", "/repos/o/r", "-H", "X-HTTP-Method-Override: DELETE" },
    ["unknown flag"] = { "api", "--method", "GET", "/repos/o/r", "--new-flag" },
    ["method without a value"] = { "api", "/repos/o/r", "--method" },
    ["two endpoints"] = { "api", "--method", "GET", "/repos/o/r", "/repos/o/s" },
    ["method after a terminator"] = { "api", "--", "/repos/o/r", "--method", "GET" },
    ["pr merge"] = { "pr", "merge", 1 },
    ["pr checkout"] = { "pr", "checkout", 1 },
    ["auth switch"] = { "auth", "switch" },
    ["auth token"] = { "auth", "token" },
    ["global flag before the command"] = { "--repo", "o/r", "pr", "view" },
    ["unknown subcommand"] = { "extension", "thing" },
    ["nothing"] = {},
  }
  for name, args in pairs(mutations) do
    it("treats as a mutation: " .. name, function()
      assert.are.same({ name, "mutation" }, { name, classify(args).kind })
    end)
  end

  it("considers headers added by the gateway", function()
    local args = { "api", "--method", "GET", "/repos/o/r" }
    assert.are.equal("read", classify(args, { "Accept: application/json" }).kind)
    assert.are.equal("mutation", classify(args, { "x-http-method-override: DELETE" }).kind)
  end)

  it("classifies every built-in GraphQL document by its module", function()
    require("octo.gh.fragments").setup()
    local queries, all_mutations = require "octo.gh.queries", require "octo.gh.mutations"
    queries.setup()
    all_mutations.setup()
    local function check(module, kind)
      local count = 0
      for name, document in pairs(module) do
        if type(document) == "string" then
          count = count + 1
          local complete = document:gsub("%%s", "")
          assert.are.same({ name, kind }, { name, classify(graphql(complete)).kind })
        end
      end
      assert.is_true(count > 20)
    end
    check(queries, "read")
    -- Placeholders are removed, so some of these cannot be parsed; none may pass as a read.
    check(all_mutations, "mutation")
  end)
end)

describe("gh request scope:", function()
  local function scope_of(args, declared)
    local classification = classify(args)
    assert.are.equal("read", classification.kind)
    return request_scope.of(classification, declared)
  end

  local function get(endpoint, ...)
    return { "api", "--method", "GET", endpoint, ... }
  end

  it("comes from GraphQL variables and literals", function()
    local query = "query($o: String!, $n: String!) { repository(owner: $o, name: $n) { id } }"
    assert.are.same({ "owner/name" }, scope_of(graphql(query, "-F", "o=Owner", "-F", "n=Name")).repos)
    assert.are.same({ "o/r" }, scope_of(graphql '{ repository(owner: "o", name: "r") { id } }').repos)
    assert.is_nil(scope_of(graphql(query, "-F", "o=Owner")))
    assert.is_nil(scope_of(graphql "{ node(id: 1) { id } }"))
  end)

  it("comes from REST paths and absolute URLs", function()
    assert.are.same({ "o/r.nvim" }, scope_of(get "/repos/O/r.nvim/pulls?state=open").repos)
    local absolute = scope_of(get "https://api.github.com/repos/o/r/pulls/1")
    assert.are.same({ "o/r" }, absolute.repos)
    assert.are.equal("github.com", absolute.hostname)
    assert.are.equal("ghe.example", scope_of(get "https://ghe.example/api/v3/repos/o/r").hostname)
    assert.is_nil(scope_of(get "/repos/{owner}/{repo}/branches"))
    assert.is_nil(scope_of(get "/notifications"))
    assert.is_nil(scope_of(get "/user/repos/o/r"))
  end)

  it("comes from subcommand flags and arguments", function()
    assert.are.same({ "o/r" }, scope_of({ "pr", "list", "--repo", "o/r" }).repos)
    assert.are.same({ "o/r" }, scope_of({ "pr", "list", "-R=o/r" }).repos)
    local on_host = scope_of { "issue", "view", 1, "--repo=ghe.example/o/r" }
    assert.are.same({ { "o/r" }, "ghe.example" }, { on_host.repos, on_host.hostname })
    assert.are.same({ "o/r" }, scope_of({ "pr", "view", "https://github.com/o/r/pull/1" }).repos)
    assert.are.same({ "o/r" }, scope_of({ "repo", "view", "o/r" }).repos)
    assert.are.same({ "acme" }, scope_of({ "project", "view", 1, "--owner", "acme" }).owners)
    assert.is_nil(scope_of { "run", "list", "--limit", 5 })
  end)

  it("comes from search qualifiers, ignoring phrases and exclusions", function()
    local query = "query($prompt: String!) { search(query: $prompt, type: ISSUE) { issueCount } }"
    local function search(prompt)
      local scope = scope_of(graphql(query, "-F", "prompt=" .. prompt))
      return { scope.repos, scope.owners }
    end
    assert.are.same({ { "o/a", "o/b" }, { "acme" } }, search "is:pr repo:o/a (REPO:O/B OR org:Acme) bug")
    assert.are.same({ { "o/a" }, {} }, search 'repo:"o/a" "see repo:o/quoted" -repo:o/excluded author:@me')
    assert.are.same({ {}, {} }, search "flaky test user:@me")
    local rest = scope_of(get "search/issues?q=repo%3Ao%2Fr+is%3Aopen&per_page=1")
    assert.are.same({ "o/r" }, rest.repos)
  end)

  it("covers every repository and owner of a search command", function()
    local scope = scope_of { "search", "prs", "is:open repo:o/c", "--repo", "o/a", "-R=o/b,O/D", "--owner=Acme" }
    assert.are.same({ { "o/a", "o/b", "o/d", "o/c" }, { "acme" } }, { scope.repos, scope.owners })
    assert.are.same({}, scope_of({ "search", "issues", "flaky test" }).repos)
    for _, args in ipairs { { "--state", "open", "repo:o/a" }, { "--", "repo:o/a" }, { "bug", "--draft", "repo:o/a" } } do
      local command = vim.list_extend({ "search", "prs" }, args)
      assert.are.same({ "o/a" }, scope_of(command).repos)
    end
    assert.are.same({}, scope_of({ "search", "prs", "--", "-repo:o/a" }).repos)
    assert.are.same({}, scope_of({ "search", "prs", "--owner=@me" }).owners)
    -- Elsewhere gh keeps only the last value of a repeated flag.
    assert.are.same({ "o/b" }, scope_of({ "pr", "list", "--repo", "o/a", "--repo", "o/b" }).repos)
  end)

  it("does not let an account declaration hide a named repository", function()
    local scope, contradiction = request_scope.of(classify(get "/repos/o/r/pulls"), "account")
    assert.are.same({ "o/r" }, scope.repos)
    assert.is_truthy(contradiction:find("o/r", 1, true))
    scope, contradiction = request_scope.of(classify(get "/repos/o/r"), "mutation-preflight")
    assert.are.same({}, scope.repos)
    assert.is_nil(contradiction)
  end)

  it("accepts declarations and rejects malformed ones", function()
    local node = graphql "{ node(id: 1) { id } }"
    assert.are.same({ {}, {} }, { scope_of(node, "account").repos, scope_of(node, "account").owners })
    assert.are.same({ "o/r" }, scope_of(node, { repo = "O/r" }).repos)
    assert.are.same({ "acme" }, scope_of(node, { owner = "Acme" }).owners)
    for _, declared in ipairs { {}, { repo = "r" }, { repo = 1 }, { owner = "a b" }, "acount", true } do
      assert.is_nil(scope_of(node, declared))
    end
  end)
end)
