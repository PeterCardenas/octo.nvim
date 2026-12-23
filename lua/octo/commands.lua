---@diagnostic disable
local constants = require "octo.constants"
local context = require "octo.context"
local git = require "octo.git"
local navigation = require "octo.navigation"
local gh = require "octo.gh"
local graphql = require "octo.gh.graphql"
local queries = require "octo.gh.queries"
local mutations = require "octo.gh.mutations"
local picker = require "octo.picker"
local reviews = require "octo.reviews"
local uri = require "octo.uri"
local window = require "octo.ui.window"
local writers = require "octo.ui.writers"
local utils = require "octo.utils"
local config = require "octo.config"
local vim = vim

-- a global variable where command handlers can access the details of the last
-- command ran.
--
-- this came into existence since some commands like "comment add" need to
-- understand the line range the comment should be created on.
-- this is problematic without the command options as you exit visual mode when
-- enterting the command line.
---@type vim.api.keyset.create_user_command.command_args?
OctoLastCmdOpts = nil

local M = {}
local review_thread_resolution_queues = {}

---@param review Review?
---@return fun()?
local function begin_review_thread_mutation(review)
  if review and type(review.begin_thread_mutation) == "function" then
    return review:begin_thread_mutation()
  end
end

---Host of the repository shown in an octo:// buffer, nil when its URI leaves it to the default.
---@param bufnr? integer
---@return string?
local function get_hostname_from_uri(bufnr)
  local ok, bufname = pcall(vim.api.nvim_buf_get_name, bufnr or vim.api.nvim_get_current_buf())
  if not ok then
    bufname = vim.fn.bufname()
  end
  local info = uri.parse(bufname)
  return info and info.hostname or nil
end

---Host a buffer was actually loaded from. It can differ from the one its URI implies.
---@param buffer OctoBuffer
---@return string?
local function get_hostname_from_buffer(buffer)
  return buffer.hostname or get_hostname_from_uri(buffer.bufnr)
end

local function merge_tables(t1, t2)
  local result = vim.deepcopy(t1)
  for k, v in pairs(t2) do
    if type(v) == "table" and type(result[k]) == "table" then
      result[k] = merge_tables(result[k], v)
    else
      result[k] = v
    end
  end
  return result
end

---@param bufnr integer
---@param comment_metadata CommentMetadata?
---@return integer?
local function get_live_reaction_line(bufnr, comment_metadata)
  if not comment_metadata or not comment_metadata.extmark then
    return
  end
  local mark =
    vim.api.nvim_buf_get_extmark_by_id(bufnr, constants.OCTO_COMMENT_NS, comment_metadata.extmark, { details = true })
  if not mark[1] or not mark[3] then
    return
  end
  local _, end_line = utils.get_extmark_region(bufnr, mark)
  return end_line and end_line + 3 or nil
end

---@param subscribable_id string
---@param current_subscription octo.SubscriptionState
---@param display_name string
---@param on_success fun(new_subscription_state: octo.SubscriptionState): nil
local function update_subscription(subscribable_id, current_subscription, display_name, on_success)
  ---@type {[string]: octo.SubscriptionState}
  local subscription_options = {
    Subscribe = "SUBSCRIBED",
    Unsubscribe = "UNSUBSCRIBED",
    Ignore = "IGNORED",
  }
  vim.ui.select(vim.fn.keys(subscription_options), {
    prompt = "Select subscription state:",
  }, function(choice)
    if choice == nil then
      utils.info(
        "Subscription update cancelled. You are still " .. utils.title_case(current_subscription or "UNSUBSCRIBED")
      )
      return
    end
    local state = subscription_options[choice]
    gh.api.graphql {
      query = mutations.update_subscription,
      fields = { subscribable_id = subscribable_id, state = state },
      jq = ".data.updateSubscription.subscribable.viewerSubscription",
      opts = {
        cb = gh.create_callback {
          success = function()
            utils.info("Subscription updated to " .. state .. " for " .. display_name)
            on_success(state)
          end,
        },
      },
    }
  end)
end

function M.setup()
  vim.api.nvim_create_user_command("Octo", function(opts)
    OctoLastCmdOpts = opts
    require("octo.commands").octo(unpack(opts.fargs))
    OctoLastCmdOpts = nil
  end, { complete = require("octo.completion").octo_command_complete, nargs = "*", range = true })
  local conf = config.values

  local card_commands
  if conf.default_to_projects_v2 then
    card_commands = {
      set = function()
        M.set_project_v2_card()
      end,
      remove = function()
        M.remove_project_v2_card()
      end,
    }
  end

  -- supported commands
  M.commands = {
    workflow = {
      edit = function()
        local workflow = require "octo.workflow_runs"
        local current_wf = workflow.current_wf

        if current_wf then
          workflow.edit(current_wf.workflowName)
          return
        end

        workflow.workflow_list {
          cb = workflow.edit,
        }
      end,
      list = function()
        local workflow = require "octo.workflow_runs"
        workflow.workflow_list {
          cb = workflow.edit,
        }
      end,
    },
    run = {
      list = function()
        local function co_wrapper()
          require("octo.workflow_runs").list()
        end

        local co = coroutine.create(co_wrapper)
        coroutine.resume(co)
      end,
    },
    actions = function()
      M.actions()
    end,
    search = function(...)
      M.search(...)
    end,
    limits = function()
      require("octo.ratelimit").show_rate_limits()
    end,
    discussion = {
      browser = function()
        navigation.open_in_browser()
      end,
      edit = function(...)
        utils.get_discussion(...)
      end,
      reload = function()
        M.reload { verbose = true }
      end,
      mark = function()
        M.mark()
      end,
      unmark = function()
        M.mark { undo = true }
      end,
      list = function(repo, ...)
        local opts = M.process_varargs(repo, ...)
        picker.discussions(opts)
      end,
      category = context.within_discussion(function(buffer)
        local node = buffer:discussion()
        require("octo.discussions").change_category {
          repo = node.repository.nameWithOwner,
          current_category = node.category.name,
          discussion_id = node.id,
        }
      end),
      create = function(repo, ...)
        local opts = M.process_varargs(repo, ...)

        if not opts.repo then
          utils.error "No repo found"
          return
        end

        require("octo.discussions").create(opts)
      end,
      reopen = context.within_discussion(function(buffer)
        gh.api.graphql {
          query = mutations.reopen_discussion,
          fields = { discussion_id = buffer:discussion().id },
          jq = ".data.reopenDiscussion.discussion.id",
          opts = {
            cb = gh.create_callback {
              success = function(response_id)
                if response_id == buffer:discussion().id then
                  utils.info "Discussion reopened"
                end
              end,
            },
          },
        }
      end),
      search = function(repo, ...)
        local opts = M.process_varargs(repo, ...)
        if utils.is_blank(opts.repo) then
          utils.error "Cannot find repo"
          return
        end
        local prompt = "is:discussion "
        for k, v in pairs(opts) do
          prompt = prompt .. k .. ":" .. v .. " "
        end
        opts.prompt = prompt
        opts.type = "DISCUSSION"
        picker.search(opts)
      end,
      close = context.within_discussion(function(buffer)
        --https://docs.github.com/en/graphql/reference/enums#discussionclosereason
        local reasons = {
          "Duplicate",
          "Outdated",
          "Resolved",
        }
        vim.ui.select(reasons, {
          prompt = "Select a reason for closing the discussion:",
        }, function(reason)
          if not reason then
            return
          end

          gh.api.graphql {
            query = mutations.close_discussion,
            fields = { discussion_id = buffer:discussion().id, reason = string.upper(reason) },
            jq = ".data.closeDiscussion.discussion.id",
            opts = {
              cb = gh.create_callback {
                success = function(response_id)
                  if response_id == buffer:discussion().id then
                    utils.info("Discussion closed with reason: " .. reason)
                  end
                end,
              },
            },
          }
        end)
      end),
      subscription = context.within_discussion(function(buffer)
        local discussion = buffer:discussion()
        update_subscription(
          discussion.id,
          discussion.viewerSubscription,
          "discussion #" .. discussion.number,
          function(new_subscription_state)
            discussion.viewerSubscription = new_subscription_state
          end
        )
      end),
    },
    type = {
      add = context.within_issue(function(buffer)
        local owner, repo = utils.split_repo(buffer.repo)

        gh.api.graphql {
          query = queries.issue_types,
          jq = ".data.repository.issueTypes.nodes",
          F = {
            owner = owner,
            name = repo,
          },
          opts = {
            hostname = buffer.hostname,
            cb = gh.create_callback {
              success = function(response)
                if utils.is_blank(response) then
                  utils.error("No issue types found for " .. buffer.repo)
                  return
                end

                ---@type octo.IssueType[]
                local types = vim.json.decode(response)
                if #types == 0 then
                  utils.error("No issue types found for " .. buffer.repo)
                  return
                end

                vim.ui.select(types, {
                  prompt = "Select an issue type to add:",
                  ---@param item octo.IssueType
                  format_item = function(item)
                    return item.name
                  end,
                }, function(selected_type)
                  if not selected_type then
                    return
                  end

                  gh.api.graphql {
                    query = mutations.update_issue_issue_type,
                    F = {
                      issue_id = buffer:issue().id,
                      issue_type_id = selected_type.id,
                    },
                    opts = {
                      cb = gh.create_callback {
                        success = function(_)
                          utils.info("Issue type added: " .. selected_type.name)
                        end,
                      },
                    },
                  }
                end)
              end,
            },
          },
        }
      end),
      remove = context.within_issue(function(buffer)
        local current_type = buffer:issue().issueType

        if not current_type or utils.is_blank(current_type) then
          utils.error "No issue type to remove"
          return
        end

        gh.api.graphql {
          query = mutations.update_issue_issue_type,
          F = {
            issue_id = buffer:issue().id,
          },
          opts = {
            cb = gh.create_callback {
              success = function(_)
                utils.info("Issue type removed: " .. current_type.name)
              end,
            },
          },
        }
      end),
    },
    milestone = {
      list = function(repo, ...)
        local opts = M.process_varargs(repo, ...)
        opts.cb = function(item)
          local url = item.url
          utils.info("Opening milestone in browser: " .. url)
          navigation.open_in_browser_raw(url)
        end
        picker.milestones(opts)
      end,
      add = function(milestoneTitle)
        local buffer = utils.get_current_buffer()
        if not buffer then
          utils.error "No buffer found"
          return
        end

        if not utils.is_blank(milestoneTitle) then
          utils.add_milestone(buffer:isIssue(), buffer.number, milestoneTitle)
          return
        end

        local opts = {}
        opts.cb = function(item)
          utils.add_milestone(buffer:isIssue(), buffer.number, item.title)
        end
        picker.milestones(opts)
      end,
      remove = context.within_issue_or_pr(function(buffer)
        local node = buffer:isIssue() and buffer:issue() or buffer:pullRequest()
        local milestone = node.milestone
        if utils.is_blank(milestone) then
          utils.error "No milestone to remove"
          return
        end

        utils.remove_milestone(buffer:isIssue(), buffer.number)
      end),
      create = function(milestoneTitle)
        if utils.is_blank(milestoneTitle) then
          vim.fn.inputsave()
          milestoneTitle = vim.fn.input "Enter milestone title: "
          vim.fn.inputrestore()
        end

        vim.fn.inputsave()
        local description = vim.fn.input "Enter milestone description: "
        vim.fn.inputrestore()

        utils.create_milestone(milestoneTitle, description)
      end,
    },
    parent = {
      edit = context.within_issue(function(buffer)
        local parent = buffer:issue().parent

        if utils.is_blank(parent) then
          utils.error "No parent issue found"
          return
        end

        utils.get_issue(parent.number, buffer.repo)
      end),
      remove = context.within_issue(function(buffer)
        local parent = buffer.issue().parent

        if utils.is_blank(parent) then
          utils.error "No parent issue found"
          return
        end

        gh.api.graphql {
          query = mutations.remove_subissue,
          fields = {
            parent_id = parent.id,
            child_id = buffer.issue().id,
          },
          jq = ".data.removeSubIssue.subIssue.id",
          opts = {
            cb = gh.create_callback {
              success = function(response_id)
                if response_id == buffer:issue().id then
                  utils.info "Issue removed as sub-issue"
                end
              end,
            },
          },
        }
      end),
      add = context.within_issue(function(buffer)
        local opts = {}
        opts.cb = function(selected)
          gh.api.graphql {
            query = mutations.add_subissue,
            fields = {
              parent_id = selected.obj.id,
              child_id = buffer:issue().id,
            },
            jq = ".data.addSubIssue.subIssue.id",
            opts = {
              cb = gh.create_callback {
                success = function(response_id)
                  if response_id == buffer:issue().id then
                    utils.info "Issue added as sub-issue"
                  end
                end,
              },
            },
          }
        end

        picker.issues(opts)
      end),
    },
    child = {
      add = context.within_issue(function(buffer)
        local opts = {}
        opts.cb = function(selected)
          gh.api.graphql {
            query = mutations.add_subissue,
            fields = {
              parent_id = buffer:issue().id,
              child_id = selected.obj.id,
            },
            jq = ".data.addSubIssue.subIssue.id",
            opts = {
              cb = gh.create_callback {
                success = function(response_id)
                  if response_id == selected.obj.id then
                    utils.info "Sub-issue added to the issue"
                  end
                end,
              },
            },
          }
        end

        picker.issues(opts)
      end),
    },
    issue = {
      copilot = context.within_issue(function(buffer)
        gh.issue.edit {
          buffer:issue().number,
          add_assignee = "@copilot",
          opts = {
            cb = function(_, _, exit_code)
              if exit_code == 0 then
                utils.info "GitHub Copilot assigned to the Issue"
              else
                utils.error "Failed to assign GitHub Copilot to the Issue"
              end
            end,
          },
        }
      end),
      create = function(repo)
        M.create_issue(repo)
      end,
      edit = function(...)
        utils.get_issue(...)
      end,
      close = function(stateReason)
        stateReason = stateReason or "CLOSED"
        M.change_state(stateReason)
      end,
      unpin = context.within_issue(function(buffer)
        M.pin_issue { obj = buffer:issue(), add = false }
      end),
      pin = context.within_issue(function(buffer)
        M.pin_issue { obj = buffer:issue(), add = true }
      end),
      develop = function(repo, ...)
        local buffer = utils.get_current_buffer()

        if buffer and buffer:isIssue() then
          utils.develop_issue(buffer.repo, buffer:issue().number, repo)
        else
          local opts = M.process_varargs(repo, ...)
          opts.cb = function(selected)
            utils.develop_issue(selected.repo, selected.obj.number, repo)
          end
          picker.issues(opts)
        end
      end,
      reopen = function()
        M.change_state "OPEN"
      end,
      list = function(repo, ...)
        local opts = M.process_varargs(repo, ...)
        picker.issues(opts)
      end,
      search = function(repo, ...)
        local opts = M.process_varargs(repo, ...)
        if utils.is_blank(opts.repo) then
          utils.error "Cannot find repo"
          return
        end
        local prompt = "is:issue "
        for k, v in pairs(opts) do
          prompt = prompt .. k .. ":" .. v .. " "
        end
        opts.prompt = prompt
        picker.search(opts)
      end,
      reload = function()
        M.reload { verbose = true }
      end,
      browser = function()
        navigation.open_in_browser()
      end,
      url = function()
        M.copy_url()
      end,
      subscription = context.within_issue(function(buffer)
        local issue = buffer:issue()
        update_subscription(
          issue.id,
          issue.viewerSubscription,
          "issue #" .. issue.number,
          function(new_subscription_state)
            issue.viewerSubscription = new_subscription_state
            writers.write_details(buffer.bufnr, issue, true)
          end
        )
      end),
    },
    pr = {
      copilot = context.within_pr(function(buffer)
        gh.pr.edit {
          buffer:pullRequest().number,
          add_assignee = "@copilot",
          opts = {
            cb = function(_, _, exit_code)
              if exit_code == 0 then
                utils.info "GitHub Copilot assigned to the Pull Request"
              else
                utils.error "Failed to assign GitHub Copilot to the Pull Request"
              end
            end,
          },
        }
      end),
      edit = function(...)
        utils.get_pull_request(...)
      end,
      runs = context.within_pr(function(buffer)
        require("octo.workflow_runs").list { branch = buffer:pullRequest().headRefName }
      end),
      close = function()
        local buffer = utils.get_current_buffer()
        if not buffer or not buffer:isPullRequest() then
          utils.error "Not a pull request buffer"
          return
        end

        vim.ui.input({ prompt = "Enter closing comment (optional): " }, function(body)
          if body == nil then
            return
          end

          local close_opts = {
            buffer:pullRequest().number,
            repo = buffer.repo,
            opts = {
              cb = function(_, stderr, exit_code)
                if exit_code == 0 then
                  M.reload { bufnr = buffer.bufnr }
                  return
                end

                if not utils.is_blank(stderr) then
                  utils.error(stderr)
                else
                  utils.error "Failed to close pull request"
                end
              end,
            },
          }

          if not utils.is_blank(body) then
            close_opts.comment = body
          end

          gh.pr.close(close_opts)
        end)
      end,
      reopen = function()
        M.change_state "OPEN"
      end,
      list = function(repo, ...)
        local opts = M.process_varargs(repo, ...)
        picker.prs(opts)
      end,
      checkout = function()
        local buffer = utils.get_current_buffer()

        if not buffer or not buffer:isPullRequest() then
          picker.prs {
            cb = function(selected)
              utils.checkout_pr(selected.obj.number)
            end,
          }
          return
        end
        if not utils.in_pr_repo() then
          return
        end
        utils.checkout_pr(buffer:pullRequest().number)
      end,
      create = function(...)
        M.create_pr(...)
      end,
      commits = context.within_pr(function(buffer)
        picker.commits(buffer)
      end),
      changes = context.within_pr(function(buffer)
        picker.changed_files(buffer)
      end),
      diff = function()
        M.show_pr_diff()
      end,
      merge = function(...)
        M.merge_pr(...)
      end,
      checks = context.within_pr(M.pr_checks),
      ready = context.within_pr(function(buffer)
        M.gh_pr_ready { pr = buffer:pullRequest(), bufnr = buffer.bufnr, undo = false }
      end),
      draft = context.within_pr(function(buffer)
        M.gh_pr_ready { pr = buffer:pullRequest(), bufnr = buffer.bufnr, undo = true }
      end),
      search = function(repo, ...)
        local opts = M.process_varargs(repo, ...)
        if utils.is_blank(opts.repo) then
          utils.error "Cannot find repo"
          return
        end
        local prompt = "is:pr "
        for k, v in pairs(opts) do
          prompt = prompt .. k .. ":" .. v .. " "
        end
        opts.prompt = prompt
        opts.search_prs = true
        picker.search(opts)
      end,
      reload = function()
        M.reload { verbose = true }
      end,
      browser = function()
        navigation.open_in_browser()
      end,
      url = function()
        M.copy_url()
      end,
      sha = M.copy_sha,
      update = context.within_pr(function(buffer)
        gh.pr.update_branch {
          buffer:pullRequest().number,
          repo = buffer:pullRequest().baseRepository.nameWithOwner,
          opts = { cb = gh.create_callback {} },
        }
      end),
      subscription = context.within_pr(function(buffer)
        local pr = buffer:pullRequest()
        update_subscription(pr.id, pr.viewerSubscription, "PR #" .. pr.number, function(new_subscription_state)
          pr.viewerSubscription = new_subscription_state
          writers.write_details(buffer.bufnr, pr, true)
        end)
      end),
    },
    release = {
      list = function(repo)
        local opts = { repo = repo }
        picker.releases(opts)
      end,
      notes = function(tag_name)
        local repo = utils.get_remote_name()
        if utils.is_blank(tag_name) then
          local latest_release = gh.release.list {
            exclude_drafts = true,
            exclude_pre_releases = true,
            limit = 1,
            repo = repo,
            json = "tagName",
            jq = ".[0].tagName",
            opts = { mode = "sync" },
          }
          local prompt
          if utils.is_blank(latest_release) then
            prompt = "Enter tag name: "
          else
            prompt = "Enter tag name (latest release: " .. latest_release .. "): "
          end
          tag_name = utils.input { prompt = prompt }
        end

        gh.api.post {
          "/repos/{repo}/releases/generate-notes",
          format = { repo = repo },
          F = { tag_name = tag_name },
          jq = ".body",
          opts = {
            cb = gh.create_callback {
              success = utils.put_text_under_cursor,
            },
          },
        }
      end,
    },
    repo = {
      search = function(...)
        local args = table.pack(...)
        local opts = {}
        for i = 1, args.n do
          local kv = vim.split(args[i], "=")
          if #kv == 2 then
            opts[kv[1]] = kv[2]
          else
            kv = vim.split(args[i], ":")
            if #kv == 2 then
              opts[kv[1]] = kv[2]
            end
          end
        end
        local prompt = "is:repository "
        for k, v in pairs(opts) do
          prompt = prompt .. k .. ":" .. v .. " "
        end
        opts.prompt = prompt
        opts.type = "REPOSITORY"
        picker.search(opts)
      end,
      unstar = context.within_repo(function(buffer)
        gh.api.graphql {
          query = mutations.unstar_repo,
          fields = { repo_id = buffer:repository().id },
          jq = ".data.removeStar.starrable.id",
          opts = {
            cb = gh.create_callback {
              success = function()
                utils.info("Unstarred " .. buffer:repository().nameWithOwner)
              end,
            },
          },
        }
      end),
      star = context.within_repo(function(buffer)
        gh.api.graphql {
          query = mutations.star_repo,
          fields = { repo_id = buffer:repository().id },
          jq = ".data.addStar.starrable.id",
          opts = {
            cb = gh.create_callback {
              success = function()
                utils.info("Starred " .. buffer:repository().nameWithOwner)
              end,
            },
          },
        }
      end),
      list = function(login)
        local opts = { login = login }

        if not opts.login then
          if vim.g.octo_viewer then
            opts.login = vim.g.octo_viewer
          else
            local remote_hostname = utils.get_remote_host()
            opts.login = gh.get_user_name(remote_hostname)
          end
        end

        picker.repos(opts)
      end,
      view = function(repo)
        if repo == nil and utils.cwd_is_git() then
          repo = utils.get_remote_name()
          utils.get_repo(nil, repo)
        elseif repo == nil then
          utils.error "Argument for repo name is required"
        else
          utils.get_repo(nil, repo)
        end
      end,
      fork = function()
        utils.fork_repo()
      end,
      browser = function()
        navigation.open_in_browser()
      end,
      url = function()
        M.copy_url()
      end,
      subscription = context.within_repo(function(buffer)
        local repo = buffer:repository()
        update_subscription(repo.id, repo.viewerSubscription, repo.nameWithOwner, function(new_subscription_state)
          repo.viewerSubscription = new_subscription_state
        end)
      end),
    },
    review = {
      browse = function()
        reviews.browse_review()
      end,
      start = function()
        reviews.start_review()
      end,
      resume = function()
        reviews.resume_review()
      end,
      comments = context.within_review(function(current_review)
        current_review:show_pending_comments()
      end),
      submit = function()
        reviews.submit_review()
      end,
      discard = function()
        reviews.discard_review()
      end,
      close = function()
        reviews.close_current_review()
      end,
      commit = context.within_review(function(current_review)
        picker.review_commits(current_review, function(left, right)
          current_review:focus_commit(left, right)
        end)
      end),
      thread = function()
        require("octo.reviews.thread-panel").show_review_threads(true)
      end,
    },
    gist = {
      list = function(...)
        local args = table.pack(...)
        local opts = {}
        for i = 1, args.n do
          local kv = vim.split(args[i], "=")
          opts[kv[1]] = kv[2]
        end
        picker.gists(opts)
      end,
    },
    thread = {
      resolve = function()
        M.resolve_thread()
      end,
      unresolve = function()
        M.unresolve_thread()
      end,
    },
    comment = {
      add = function()
        local current_review = reviews.get_current_review()
        if current_review and utils.in_diff_window() then
          -- if we have a current_review but no id, we are in browse mode.
          -- for now, we cannot create comments.
          -- TODO: implement 'non-review' commits here, which adds a diff commit
          -- but outside of a review.
          if current_review.id == -1 then
            utils.error "Please start or resume a review first"
            return
          end
          current_review:add_comment(false)
        else
          M.add_pr_issue_or_review_thread_comment()
        end
      end,
      suggest = context.within_review(function(current_review)
        current_review:add_comment(true)
      end),
      reply = M.add_pr_issue_or_review_thread_comment_reply,
      url = context.on_comment_in_buffer(function(comment, buffer)
        gh.api.graphql {
          query = queries.comment_url,
          f = { id = comment.id },
          jq = ".data.node.url",
          opts = {
            hostname = buffer.hostname,
            scope = { repo = buffer.repo },
            cb = gh.create_callback { success = utils.copy_url },
          },
        }
      end),
      reference = function()
        M.reference_in_new_issue()
      end,
      delete = function()
        M.delete_comment()
      end,
      edits = function()
        M.comment_edits()
      end,
    },
    label = {
      create = function(label)
        M.create_label(label)
      end,
      add = function(label)
        M.add_label(label)
      end,
      remove = function(label)
        M.remove_label(label)
      end,
      edit = function(label)
        --- Get the description of a label
        --- @param search string
        --- @return table label_info
        local function get_label_info(opts)
          local item = gh.label.list {
            json = "name,description",
            search = opts.search,
            jq = ".[0]",
            opts = {
              mode = "sync",
              scope = { repo = utils.get_remote_name() },
            },
          }
          if item == "" then
            return {}
          end

          return vim.json.decode(item)
        end

        --- Change the name or description of a label
        --- @param label string
        --- @param kind string
        --- @param current_value string
        local function change_label_info(label, kind, current_value)
          vim.ui.input({
            prompt = "New " .. kind .. " for " .. label .. ": ",
            default = current_value,
          }, function(new_value)
            if utils.is_blank(new_value) then
              new_value = current_value
            end

            new_value = vim.fn.trim(new_value)

            if new_value == current_value then
              utils.info("No changes made to " .. kind .. " for " .. label)
              return
            end

            local opts = { label }
            opts[kind] = new_value
            gh.label.edit(opts)

            utils.info("Updated " .. kind .. " for " .. label .. " to " .. new_value)
          end)
        end

        local function cb(name)
          local info = get_label_info {
            search = name,
          }

          if utils.is_blank(info) then
            utils.error("Nothing found for " .. name)
            return
          end

          vim.ui.select(
            { "name", "description" },
            { prompt = "Edit name or description of label: " .. info.name },
            function(kind)
              if utils.is_blank(kind) then
                return
              end

              change_label_info(info.name, kind, info[kind])
            end
          )
        end

        if utils.is_blank(label) then
          picker.labels {
            cb = function(labels)
              if #labels ~= 1 then
                utils.error "Please select a single label"
                return
              end

              cb(labels[1].name)
            end,
          }
        else
          cb(label)
        end
      end,
      delete = function(label)
        local function delete_labels(labels)
          for _, label in ipairs(labels) do
            if vim.fn.confirm("Delete label: " .. label.name .. "?", "&Yes\n&No", 2) == 1 then
              gh.label.delete {
                label.name,
                yes = true,
                opts = {
                  cb = gh.create_callback {
                    success = function()
                      utils.info("Deleted label: " .. label.name)
                    end,
                  },
                },
              }
            else
              utils.info("Skipped deleting label: " .. label.name)
            end
          end
        end

        local function delete_labels_callback(labels)
          if #labels == 0 then
            utils.info "Nothing to delete"
            return
          end

          delete_labels(labels)
        end

        if utils.is_blank(label) then
          picker.labels {
            cb = delete_labels_callback,
          }
        else
          delete_labels { { name = label } }
        end
      end,
    },
    assignee = {
      add = function(...)
        M.add_user("assignee", { ... })
      end,
      remove = function(login)
        M.remove_assignee(login)
      end,
    },
    reviewer = {
      add = function(...)
        M.add_user("reviewer", { ... })
      end,
      remove = function(login)
        M.remove_reviewer(login)
      end,
    },
    reaction = {
      thumbs_up = function()
        M.reaction_action "THUMBS_UP"
      end,
      ["+1"] = function()
        M.reaction_action "THUMBS_UP"
      end,
      thumbs_down = function()
        M.reaction_action "THUMBS_DOWN"
      end,
      ["-1"] = function()
        M.reaction_action "THUMBS_DOWN"
      end,
      eyes = function()
        M.reaction_action "EYES"
      end,
      laugh = function()
        M.reaction_action "LAUGH"
      end,
      confused = function()
        M.reaction_action "CONFUSED"
      end,
      hooray = function()
        M.reaction_action "HOORAY"
      end,
      party = function()
        M.reaction_action "HOORAY"
      end,
      tada = function()
        M.reaction_action "HOORAY"
      end,
      rocket = function()
        M.reaction_action "ROCKET"
      end,
      heart = function()
        M.reaction_action "HEART"
      end,
    },
    card = card_commands,
    cardv2 = {
      set = function(...)
        M.set_project_v2_card()
      end,
      remove = function()
        M.remove_project_v2_card()
      end,
    },
    notification = {
      list = function(repo)
        local opts = {}

        if repo then
          opts.repo = repo
        elseif config.values.notifications.current_repo_only then
          opts.repo = utils.get_remote_name()
        end

        picker.notifications(opts)
      end,
    },
    poll = {
      start = function()
        require("octo.polling").start()
      end,
      stop = function()
        require("octo.polling").stop()
      end,
      toggle = function()
        require("octo.polling").toggle()
      end,
      status = function()
        local polling = require "octo.polling"
        local s = polling.status()
        local lines = {
          string.format("Polling enabled: %s", tostring(s.enabled)),
          string.format("Timer running: %s", tostring(s.running)),
          string.format("Tracked buffers: %d", s.tracked_count),
        }
        for bufnr, entry in pairs(s.buffers) do
          table.insert(
            lines,
            string.format(
              "  buf %d: %s/%s #%d (%s)%s",
              bufnr,
              entry.owner,
              entry.name,
              entry.number,
              entry.kind,
              entry.remote_changed and " [remote changed]" or ""
            )
          )
        end
        utils.info(table.concat(lines, "\n"))
      end,
      apply = function()
        require("octo.polling").apply_pending()
      end,
    },
  }

  setmetatable(M.commands.pr, {
    __call = function(_)
      utils.get_pull_request_for_current_branch(function(pr)
        utils.open_name("edit", utils.get_pull_request_uri(pr.number, pr.repo))
      end)
    end,
  })

  setmetatable(M.commands.review, {
    __call = function(_)
      reviews.start_or_resume_review()
    end,
  })

  setmetatable(M.commands.notification, {
    __call = function(_)
      picker.notifications()
    end,
  })

  local user_defined_commands = config.values.commands
  M.commands = merge_tables(M.commands, user_defined_commands)
end

function M.process_varargs(repo, ...)
  local args = table.pack(...)
  if utils.is_blank(repo) then
    repo = utils.get_remote_name()
  elseif string.find(repo, ":") or string.find(repo, "=") then
    args.n = args.n + 1
    table.insert(args, 1, repo)
    repo = utils.get_remote_name()
  elseif #vim.split(repo, "/") ~= 2 then
    table.insert(args, repo)
    args.n = args.n + 1
    repo = utils.get_remote_name()
  end
  local opts = {}
  for i = 1, args.n do
    local kv = vim.split(args[i], "=")
    if #kv == 2 then
      opts[kv[1]] = kv[2]
    else
      kv = vim.split(args[i], ":")
      if #kv == 2 then
        opts[kv[1]] = kv[2]
      end
    end
  end
  if not opts.repo then
    opts.repo = repo
  end
  return opts
end

function M.octo(object, action, ...)
  if not object then
    if config.values.enable_builtin then
      M.commands.actions()
    else
      utils.error "Missing arguments"
    end
    return
  end
  -- :Octo 42  or  :Octo 42 owner/repo
  local number = tonumber(object)
  if number then
    local repo = action or utils.get_remote_name()
    utils.open_buffer(repo, number)
    return
  end

  local o = M.commands[object]
  if not o then
    local hostname, repo, number, kind, anchor = utils.parse_url(object)
    if not (repo and number) or not vim.tbl_contains({ "issue", "pull", "discussion", "release" }, kind) then
      utils.error("Incorrect argument: " .. object)
      return
    end

    -- Compute target URI
    local target_uri
    if hostname and hostname ~= "github.com" then
      target_uri = string.format("octo://%s/%s/%s/%s", hostname, repo, kind, number)
    else
      local uri_fns = {
        issue = utils.get_issue_uri,
        pull = utils.get_pull_request_uri,
        discussion = utils.get_discussion_uri,
        release = utils.get_release_uri,
      }
      target_uri = uri_fns[kind](number, repo)
    end
    if not target_uri then
      return
    end

    -- Check if buffer already exists and is loaded
    local existing_bufnr = utils.find_named_buffer(target_uri)
    local octo_buffer = existing_bufnr and _G.octo_buffers[existing_bufnr]

    if octo_buffer then
      -- Buffer already loaded — focus existing window or switch to it
      local win
      local current_win = vim.api.nvim_get_current_win()
      local wins = { current_win, unpack(vim.api.nvim_list_wins()) }
      for _, w in ipairs(wins) do
        if vim.api.nvim_win_get_buf(w) == existing_bufnr then
          win = w
          break
        end
      end
      if win then
        vim.api.nvim_set_current_win(win)
      else
        vim.api.nvim_set_current_buf(existing_bufnr)
      end
      if anchor then
        vim.b[existing_bufnr].octo_pending_anchor = anchor
        vim.b[existing_bufnr].octo_pending_anchor_live_complete = nil
        if require("octo").navigate_to_anchor(octo_buffer, anchor) then
          vim.b[existing_bufnr].octo_pending_anchor = nil
        end
      end
    else
      -- Buffer doesn't exist yet — create and load it
      utils.open_name("edit", target_uri)
      -- Store anchor for post-load navigation (buffer loads asynchronously)
      if anchor then
        local bufnr = vim.api.nvim_get_current_buf()
        vim.b[bufnr].octo_pending_anchor = anchor
        vim.b[bufnr].octo_pending_anchor_live_complete = nil
      end
    end
  else
    if type(o) == "function" then
      if object == "search" then
        o(action, ...)
      else
        o(...)
      end
      return
    end

    local a = o[action] or o
    if not a then
      utils.error(action and "Incorrect action: " .. action or "No action specified")
      return
    end

    local ok = pcall(a, ...)
    if not ok then
      utils.error(action and "Failed action: " .. action)
      return
    end
  end
end

local function add_top_level_comment(buffer, comment, kind)
  local timeline_line
  if config.values.timeline_order == "newest_first" and type(buffer.get_timeline_start_line) == "function" then
    timeline_line = buffer:get_timeline_start_line()
  end

  local start_line, end_line
  if timeline_line then
    start_line, end_line = writers.insert_comment(buffer.bufnr, comment, kind, timeline_line)
    vim.api.nvim_win_set_cursor(0, { start_line + 2, 0 })
  else
    start_line, end_line = writers.write_comment(buffer.bufnr, comment, kind)
    vim.cmd [[normal Gk]]
  end

  if timeline_line and kind == "IssueComment" then
    require("octo.folds").create(buffer.bufnr, start_line + 1, end_line, true)
  end

  vim.cmd [[startinsert]]
  local was_modified = vim.bo[buffer.bufnr].modified
  buffer:render_signs()
  if was_modified then
    vim.bo[buffer.bufnr].modified = true
  end
end

--- Adds a new comment to an issue/PR or a review thread
function M.add_pr_issue_or_review_thread_comment(body)
  body = body or " "
  local buffer = utils.get_current_buffer()

  if not buffer then
    return
  end

  local comment_kind
  local comment = {
    id = -1,
    author = { login = vim.g.octo_viewer },
    createdAt = os.date "!%FT%TZ",
    body = body,
    viewerCanUpdate = true,
    viewerCanDelete = true,
    viewerDidAuthor = true,
    reactionGroups = {
      { content = "THUMBS_UP", users = { totalCount = 0 } },
      { content = "THUMBS_DOWN", users = { totalCount = 0 } },
      { content = "LAUGH", users = { totalCount = 0 } },
      { content = "HOORAY", users = { totalCount = 0 } },
      { content = "CONFUSED", users = { totalCount = 0 } },
      { content = "HEART", users = { totalCount = 0 } },
      { content = "ROCKET", users = { totalCount = 0 } },
      { content = "EYES", users = { totalCount = 0 } },
    },
  }

  local _thread = buffer:get_thread_at_cursor()
  if not utils.is_blank(_thread) and buffer:isReviewThread() then
    comment_kind = "PullRequestReviewComment"

    -- are we trying to add a review comment while in 'review browse' mode?
    local current_review = reviews.get_current_review()
    if current_review == nil or current_review.id == -1 then
      utils.error "Please start or resume a review first"
      return
    end

    comment.pullRequestReview = { id = current_review.id }
    comment.state = "PENDING"
    comment.replyTo = _thread.replyTo
    comment.replyToRest = _thread.replyToRest
  elseif not utils.is_blank(_thread) and not buffer:isReviewThread() then
    comment_kind = "PullRequestReviewComment"
    comment.state = "SUBMITTED"
    comment.replyTo = _thread.replyTo
    comment.replyToRest = _thread.replyToRest
  elseif utils.is_blank(_thread) and not buffer:isReviewThread() then
    comment_kind = buffer:isDiscussion() and "DiscussionComment" or "IssueComment"
  elseif utils.is_blank(_thread) and buffer:isReviewThread() then
    utils.error "Error adding a comment to a review thread"
  end

  if comment_kind == "IssueComment" then
    add_top_level_comment(buffer, comment, comment_kind)
  elseif comment_kind == "DiscussionComment" then
    local comment_under_cursor = buffer:get_comment_at_cursor()
    if not utils.is_blank(comment_under_cursor) and vim.fn.confirm("Reply to comment?", "&Yes\n&No", 2) == 1 then
      comment.replyTo = not utils.is_blank(comment_under_cursor.replyTo) and comment_under_cursor.replyTo.id
        or comment_under_cursor.id
      local insert_index = comment_under_cursor.bufferEndLine
      local reaction_line = comment_under_cursor.reactionLine
        and get_live_reaction_line(buffer.bufnr, comment_under_cursor)
      if reaction_line then
        insert_index = math.max(insert_index, reaction_line + 1)
      end
      writers.insert_comment(buffer.bufnr, comment, comment_kind, insert_index + 1)
      vim.fn.execute(":" .. insert_index + 3)
      vim.cmd [[startinsert]]
    else
      add_top_level_comment(buffer, comment, comment_kind)
    end
  elseif comment_kind == "PullRequestReviewComment" or comment_kind == "PullRequestComment" then
    local insert_index = _thread.bufferEndLine
    local comment_under_cursor = buffer:get_comment_at_cursor()
    local reaction_line = comment_under_cursor
      and comment_under_cursor.reactionLine
      and get_live_reaction_line(buffer.bufnr, comment_under_cursor)
    if reaction_line then
      insert_index = math.max(insert_index, reaction_line + 1)
    end
    writers.insert_comment(buffer.bufnr, comment, comment_kind, insert_index + 1)
    vim.fn.execute(":" .. insert_index + 3)
    vim.cmd [[startinsert]]
  end

  -- drop undo history
  utils.clear_history()
end

local format_reply = function(body)
  local lines = vim.split(body, "\n")
  local reply = ""
  for _, line in ipairs(lines) do
    reply = reply .. "> " .. line .. "\n"
  end
  reply = reply .. "\n"

  return reply
end

M.add_pr_issue_or_review_thread_comment_reply = function()
  local buffer = utils.get_current_buffer()

  if not buffer then
    return
  end

  local comment = buffer:get_comment_at_cursor()
  if not comment then
    utils.error "The cursor does not seem to be located at any comment"
    return
  end

  local reply_body = format_reply(comment.body)
  local quoted_line_count = #vim.split(comment.body, "\n", { plain = true })
  local existing_drafts = {}
  for _, metadata in ipairs(buffer.commentsMetadata or {}) do
    existing_drafts[metadata] = true
  end
  M.add_pr_issue_or_review_thread_comment(reply_body)

  local reply_draft
  for _, metadata in ipairs(buffer.commentsMetadata or {}) do
    if metadata.id == -1 and not existing_drafts[metadata] then
      reply_draft = metadata
      break
    end
  end

  -- Use the created draft's extmark so long quotes do not depend on a fixed scan window.
  vim.schedule(function()
    if
      not reply_draft
      or not vim.api.nvim_buf_is_valid(buffer.bufnr)
      or not _G.octo_buffers
      or _G.octo_buffers[buffer.bufnr] ~= buffer
    then
      return
    end
    local mark = vim.api.nvim_buf_get_extmark_by_id(
      buffer.bufnr,
      constants.OCTO_COMMENT_NS,
      reply_draft.extmark,
      { details = true }
    )
    if not mark[1] or not mark[3] then
      return
    end
    local body_start = utils.get_extmark_region(buffer.bufnr, mark)
    local quote_end_line = body_start + quoted_line_count
    local line = vim.api.nvim_buf_get_lines(buffer.bufnr, quote_end_line - 1, quote_end_line, false)[1]
    if line and line:match "^>" then
      -- Insert a body row within the quoted block so typing remains inside its extmark.
      vim.api.nvim_buf_set_lines(buffer.bufnr, quote_end_line, quote_end_line, false, { "" })
      local updated_mark = vim.api.nvim_buf_get_extmark_by_id(
        buffer.bufnr,
        constants.OCTO_COMMENT_NS,
        reply_draft.extmark,
        { details = true }
      )
      if not updated_mark[1] or not updated_mark[3] then
        return
      end
      local end_row =
        math.min(math.max(updated_mark[3].end_row, quote_end_line + 2), vim.api.nvim_buf_line_count(buffer.bufnr))
      vim.api.nvim_buf_set_extmark(buffer.bufnr, constants.OCTO_COMMENT_NS, updated_mark[1], updated_mark[2], {
        id = reply_draft.extmark,
        end_row = end_row,
        end_col = updated_mark[3].end_col,
        right_gravity = true,
        end_right_gravity = false,
      })
      vim.api.nvim_win_set_cursor(0, { quote_end_line + 1, 0 })
      vim.cmd [[startinsert]]
    end
  end)
end

function M.delete_comment()
  local buffer = utils.get_current_buffer()
  if not buffer then
    return
  end

  local comment = buffer:get_comment_at_cursor()
  if not comment then
    utils.error "The cursor does not seem to be located at any comment"
    return
  end
  if tonumber(comment.id) == -1 and comment.creating then
    utils.error "Cannot delete a comment while it is being created; wait for the save to finish, then delete it."
    return
  end

  local choice = vim.fn.confirm("Delete comment?", "&Yes\n&No\n&Cancel", 2)
  if choice ~= 1 then
    return
  end

  local function read_comment_body(target_buffer, target_comment)
    local mark = vim.api.nvim_buf_get_extmark_by_id(
      target_buffer.bufnr,
      constants.OCTO_COMMENT_NS,
      target_comment.extmark,
      { details = true }
    )
    if not mark[1] or not mark[3] then
      return nil
    end
    local _, _, body = utils.get_extmark_region(target_buffer.bufnr, mark)
    return body
  end

  local confirmed_body = read_comment_body(buffer, comment) or comment.body
  local target_id = comment.id
  local target_extmark = comment.extmark
  local originating_review = comment.kind == "PullRequestReviewComment" and reviews.get_current_review() or nil
  local originating_thread = comment.kind == "PullRequestReviewComment" and buffer:get_thread_at_cursor() or nil
  local originating_thread_id = originating_thread and originating_thread.threadId
  local function remove_comment_from_buffer()
    local current_buffer = _G.octo_buffers and _G.octo_buffers[buffer.bufnr]
    if current_buffer then
      buffer = current_buffer
      local live_comment
      for _, candidate in ipairs(buffer.commentsMetadata or {}) do
        local matches_target = tonumber(target_id) == -1 and candidate.extmark == target_extmark
          or tonumber(target_id) ~= -1 and candidate.id == target_id
        if matches_target then
          live_comment = candidate
          break
        end
      end
      if not live_comment then
        return false
      end
      comment = live_comment
    elseif comment.extmark ~= target_extmark then
      return false
    end

    local mark =
      vim.api.nvim_buf_get_extmark_by_id(buffer.bufnr, constants.OCTO_COMMENT_NS, comment.extmark, { details = true })
    if not mark[1] or not mark[3] then
      return false
    end
    local _, _, live_body = utils.get_extmark_region(buffer.bufnr, mark)
    local converted_to_draft = false
    if type(live_body) == "string" and live_body ~= confirmed_body then
      comment.body = live_body
      if tonumber(comment.id) ~= -1 and not utils.is_blank(live_body) then
        converted_to_draft = true
        comment.id = -1
        comment.savedBody = ""
        if type(comment.replyTo) == "table" then
          comment.replyToRest = comment.replyToRest
            or (type(comment.replyTo.url) == "string" and utils.extract_rest_id(comment.replyTo.url))
          comment.replyTo = comment.replyTo.id
        end
        if comment.kind == "PullRequestReviewComment" and comment.state == "PENDING" and originating_review then
          comment.reviewId = originating_review.id
          if utils.is_blank(comment.replyTo) and originating_thread_id then
            for _, thread_metadata in pairs(buffer.threadsMetadata or {}) do
              if tostring(thread_metadata.threadId) == tostring(originating_thread_id) then
                thread_metadata.threadId = -1
                thread_metadata.replyTo = nil
                thread_metadata.replyToRest = nil
              end
            end
          end
        end
        comment.creating = nil
        comment.updating = nil
        comment.queuedBody = nil
      end
      comment.dirty = true
      vim.bo[buffer.bufnr].modified = true
    end

    if converted_to_draft then
      return true
    end

    if
      tonumber(comment.id) ~= -1
      and (
        comment.dirty
        or comment.creating
        or comment.updating
        or comment.queuedBody
        or (type(comment.body) == "string" and comment.body ~= comment.savedBody)
      )
    then
      return true
    end

    local live_start_line = mark[1] + 1
    local live_end_line = mark[3].end_row + 1
    local first_line = math.max(0, live_start_line - 2)
    local last_line = live_end_line + (comment.reactionLine and 1 or -1)
    vim.api.nvim_buf_set_lines(buffer.bufnr, first_line, last_line, false, {})
    if comment.reactionLine then
      vim.api.nvim_buf_clear_namespace(buffer.bufnr, constants.OCTO_REACTIONS_VT_NS, first_line, last_line)
    end
    if comment.vtExtmark then
      vim.api.nvim_buf_del_extmark(buffer.bufnr, constants.OCTO_COMMENT_VT_NS, comment.vtExtmark)
    end
    vim.api.nvim_buf_del_extmark(buffer.bufnr, constants.OCTO_COMMENT_NS, comment.extmark)

    local updated = {}
    for _, candidate in ipairs(buffer.commentsMetadata or {}) do
      if candidate.extmark ~= comment.extmark then
        table.insert(updated, candidate)
      end
    end
    buffer.commentsMetadata = updated
    return true
  end

  local function remove_review_thread_section(thread_id)
    if not vim.api.nvim_buf_is_valid(buffer.bufnr) then
      return false
    end

    local thread_mark_id ---@type integer?
    local thread_mark
    for mark_id, metadata in pairs(buffer.threadsMetadata or {}) do
      if tostring(metadata.threadId) == tostring(thread_id) then
        local numeric_mark_id = tonumber(mark_id)
        if numeric_mark_id then
          thread_mark = vim.api.nvim_buf_get_extmark_by_id(
            buffer.bufnr,
            constants.OCTO_THREAD_NS,
            numeric_mark_id,
            { details = true }
          )
          if thread_mark[1] and thread_mark[3] then
            thread_mark_id = numeric_mark_id
            break
          end
        end
      end
    end
    if not thread_mark_id or not thread_mark or not thread_mark[3].end_row then
      return false
    end

    local start_row = thread_mark[1]
    local end_row = thread_mark[3].end_row
    local comments_in_section = {}
    for _, candidate in ipairs(buffer.commentsMetadata or {}) do
      local mark = vim.api.nvim_buf_get_extmark_by_id(
        buffer.bufnr,
        constants.OCTO_COMMENT_NS,
        candidate.extmark,
        { details = true }
      )
      if not mark[1] or not mark[3] or type(mark[3].end_row) ~= "number" then
        return false
      end
      if mark[1] >= start_row and mark[1] < end_row then
        local _, _, live_body = utils.get_extmark_region(buffer.bufnr, mark)
        if
          type(live_body) ~= "string"
          or type(candidate.savedBody) ~= "string"
          or live_body ~= candidate.savedBody
          or candidate.dirty
          or candidate.creating
          or candidate.updating
          or candidate.queuedBody
          or (type(candidate.body) == "string" and candidate.body ~= candidate.savedBody)
        then
          return false
        end
        table.insert(comments_in_section, candidate)
      end
    end

    for _, candidate in ipairs(comments_in_section) do
      vim.api.nvim_buf_del_extmark(buffer.bufnr, constants.OCTO_COMMENT_NS, candidate.extmark)
      if candidate.vtExtmark then
        vim.api.nvim_buf_del_extmark(buffer.bufnr, constants.OCTO_COMMENT_VT_NS, candidate.vtExtmark)
      end
    end
    local removed_extmarks = {}
    for _, candidate in ipairs(comments_in_section) do
      removed_extmarks[candidate.extmark] = true
    end
    local remaining_comments = {}
    for _, candidate in ipairs(buffer.commentsMetadata or {}) do
      if not removed_extmarks[candidate.extmark] then
        table.insert(remaining_comments, candidate)
      end
    end
    buffer.commentsMetadata = remaining_comments

    vim.api.nvim_buf_del_extmark(buffer.bufnr, constants.OCTO_THREAD_NS, thread_mark_id)
    buffer.threadsMetadata[tostring(thread_mark_id)] = nil
    vim.api.nvim_buf_clear_namespace(buffer.bufnr, constants.OCTO_THREAD_HEADER_VT_NS, start_row, end_row)
    vim.api.nvim_buf_clear_namespace(buffer.bufnr, constants.OCTO_COMMENT_VT_NS, start_row, end_row)
    vim.api.nvim_buf_clear_namespace(buffer.bufnr, constants.OCTO_REACTIONS_VT_NS, start_row, end_row)
    vim.api.nvim_buf_clear_namespace(buffer.bufnr, constants.OCTO_DIFFHUNK_VT_NS, start_row, end_row)
    vim.api.nvim_buf_set_lines(buffer.bufnr, start_row, end_row, false, {})
    return true
  end

  local function close_review_thread_buffer(ignored_thread_id, ignored_comment_extmark, buffer_was_modified)
    local review = originating_review
    if not review or not review.layout or not vim.api.nvim_buf_is_valid(buffer.bufnr) then
      return false
    end

    for mark_id, metadata in pairs(buffer.threadsMetadata or {}) do
      if tostring(metadata.threadId) ~= tostring(ignored_thread_id) then
        return false
      end
      if not ignored_thread_id or not tonumber(mark_id) then
        return false
      end
    end
    for _, candidate in ipairs(buffer.commentsMetadata or {}) do
      if candidate.extmark ~= ignored_comment_extmark then
        return false
      end
    end
    if buffer_was_modified == nil then
      buffer_was_modified = vim.bo[buffer.bufnr].modified
    end
    if buffer_was_modified then
      return false
    end

    for _, file in ipairs(review.layout.files) do
      for _, split in ipairs { "left", "right" } do
        local thread_win = file[split .. "_winid"]
        local original_buf = file[split .. "_bufid"]
        if
          thread_win
          and original_buf
          and vim.api.nvim_win_is_valid(thread_win)
          and vim.api.nvim_win_get_buf(thread_win) == buffer.bufnr
        then
          vim.api.nvim_win_set_buf(thread_win, original_buf)
          pcall(vim.api.nvim_buf_delete, buffer.bufnr, {})
          file:place_signs()
          file:show_diff()
          return true
        end
      end
    end

    return false
  end

  if tonumber(comment.id) == -1 then
    if comment.kind == "PullRequestReviewComment" and buffer:isReviewThread() and utils.is_blank(comment.replyTo) then
      local thread = buffer:get_thread_at_cursor()
      if not remove_comment_from_buffer() then
        return
      end
      buffer:update_metadata()
      local has_local_changes = buffer:has_local_changes()
      if not has_local_changes then
        vim.bo[buffer.bufnr].modified = false
      end
      if close_review_thread_buffer(thread and thread.threadId, nil, has_local_changes) then
        return
      end
      buffer:refresh_signs_after_save()
      return
    end

    remove_comment_from_buffer()
    buffer:refresh_signs_after_save()
    return
  end

  local query
  if comment.kind == "IssueComment" then
    query = graphql("delete_issue_comment_mutation", comment.id)
  elseif comment.kind == "PullRequestReviewComment" then
    query = graphql("delete_pull_request_review_comment_mutation", comment.id)
    if not originating_thread_id then
      utils.error "Cannot find review thread for this comment"
      return
    end
  elseif comment.kind == "DiscussionComment" then
    query = graphql("delete_discussion_comment_mutation", comment.id)
  elseif comment.kind == "PullRequestReview" then
    -- Review top level comments cannot be deleted here
    return
  end

  local function is_only_comment_in_thread()
    if not originating_thread_id then
      return false
    end
    local known_thread = originating_review
      and originating_review.threads
      and originating_review.threads[tostring(originating_thread_id)]
    if known_thread then
      local known_comments = vim.tbl_get(known_thread, "comments", "nodes")
      if
        type(known_comments) ~= "table"
        or #known_comments ~= 1
        or tostring(known_comments[1].id) ~= tostring(target_id)
      then
        return false
      end
    end

    local section_start, section_end
    for mark_id, metadata in pairs(buffer.threadsMetadata or {}) do
      if tostring(metadata.threadId) == tostring(originating_thread_id) then
        local numeric_mark_id = tonumber(mark_id)
        if numeric_mark_id then
          local mark = vim.api.nvim_buf_get_extmark_by_id(
            buffer.bufnr,
            constants.OCTO_THREAD_NS,
            numeric_mark_id,
            { details = true }
          )
          if mark[1] and mark[3] and type(mark[3].end_row) == "number" then
            section_start, section_end = mark[1], mark[3].end_row
            break
          end
        end
      end
    end
    if not section_start or not section_end then
      return false
    end

    local comment_count = 0
    for _, candidate in ipairs(buffer.commentsMetadata or {}) do
      local mark = vim.api.nvim_buf_get_extmark_by_id(
        buffer.bufnr,
        constants.OCTO_COMMENT_NS,
        candidate.extmark,
        { details = true }
      )
      if not mark[1] then
        return false
      end
      if mark[1] >= section_start and mark[1] < section_end then
        comment_count = comment_count + 1
        if candidate.extmark ~= target_extmark or tostring(candidate.id) ~= tostring(target_id) then
          return false
        end
      end
    end
    return comment_count == 1
  end

  local thread_was_locally_deleted = is_only_comment_in_thread()
  local settle_thread_mutation = comment.kind == "PullRequestReviewComment"
      and begin_review_thread_mutation(originating_review)
    or nil
  gh.api.graphql {
    f = { query = query },
    opts = {
      cb = gh.create_callback {
        success = function(output)
          local success, err = pcall(function()
            -- The mutation's thread list is bounded, so section cleanup uses local comment identity instead.
            -- In issue buffers, we should hide the thread snippet
            local buffer_was_modified = vim.api.nvim_buf_is_valid(buffer.bufnr) and vim.bo[buffer.bufnr].modified
            vim.json.decode(output)

            if not remove_comment_from_buffer() then
              return
            end

            if comment.kind == "PullRequestReviewComment" and originating_review then
              local review = originating_review
              if
                tonumber(comment.id) ~= -1
                and originating_thread_id
                and type(review.mark_thread_deleted) == "function"
              then
                review:mark_thread_deleted(originating_thread_id)
              end
              local thread_was_deleted = thread_was_locally_deleted and tonumber(comment.id) ~= -1
              local deleted_pending_comment = comment.state == "PENDING"
                and tostring(comment.reviewId) == tostring(review.id)

              if deleted_pending_comment then
                review.pending_id_needs_validation = true
                if comment.id == -1 and vim.tbl_contains(buffer.commentsMetadata, comment) then
                  comment.reviewIdNeedsValidation = true
                end
              end

              if thread_was_deleted then
                remove_review_thread_section(originating_thread_id)
                if close_review_thread_buffer(nil, nil, buffer_was_modified) then
                  return
                end
              end
            end

            if vim.api.nvim_buf_is_valid(buffer.bufnr) then
              buffer:refresh_signs_after_save()
              if buffer_was_modified then
                vim.bo[buffer.bufnr].modified = true
              end
            end
          end)
          if settle_thread_mutation then
            settle_thread_mutation()
          end
          if not success then
            error(err)
          end
        end,
        failure = function(message)
          if settle_thread_mutation then
            settle_thread_mutation()
          end
          utils.error(message)
        end,
      },
    },
  }
end

function M.comment_edits()
  local buffer = utils.get_current_buffer()
  if not buffer then
    return
  end

  local node_id
  local comment = buffer:get_comment_at_cursor()
  if comment then
    node_id = comment.id
  else
    local body_metadata = buffer:get_body_at_cursor()
    if body_metadata then
      node_id = buffer.node.id
    end
  end

  if not node_id then
    utils.error "The cursor does not seem to be located at any comment or body"
    return
  end

  gh.api.graphql {
    query = queries.comment_edits,
    fields = { id = node_id },
    jq = ".data.node.userContentEdits",
    opts = {
      hostname = buffer.hostname,
      scope = { repo = buffer.repo },
      cb = gh.create_callback {
        success = function(output)
          local result = vim.json.decode(output)
          if not result or not result.nodes or #result.nodes == 0 then
            utils.info "This comment has no edit history"
            return
          end
          picker.comment_edits(result.nodes)
        end,
      },
    },
  }
end

---@param buffer OctoBuffer
---@param thread_id string
---@return integer?
local function get_live_review_thread_header_row(buffer, thread_id)
  if not vim.api.nvim_buf_is_valid(buffer.bufnr) then
    return
  end
  local marks = vim.api.nvim_buf_get_extmarks(buffer.bufnr, constants.OCTO_THREAD_NS, 0, -1, {})
  for _, mark in ipairs(marks) do
    local metadata = buffer.threadsMetadata[tostring(mark[1])]
    if metadata and tostring(metadata.threadId) == tostring(thread_id) then
      return mark[2]
    end
  end
end

---@param buffer OctoBuffer
---@param thread octo.mutations.ResolveReviewThread.thread|octo.mutations.UnresolveReviewThread.thread
---@param thread_id string
---@param review Review?
local function update_review_thread_header(buffer, thread, thread_id, review)
  local header_row = get_live_review_thread_header_row(buffer, thread_id)
  if header_row then
    local start_line = thread.originalStartLine ~= vim.NIL and thread.originalStartLine or thread.originalLine
    local commit_id = ""
    for _, review_threads in ipairs(thread.pullRequest.reviewThreads.nodes) do
      if review_threads.id == thread_id then
        commit_id = review_threads.comments.nodes[1].originalCommit.abbreviatedOid
      end
    end
    writers.write_review_thread_header(buffer.bufnr, {
      path = thread.path,
      start_line = start_line,
      end_line = thread.originalLine,
      commit = commit_id,
      isOutdated = thread.isOutdated,
      isResolved = thread.isResolved,
      subjectType = thread.subjectType,
    }, header_row)
  end
  if review then
    review:update_threads(thread.pullRequest.reviewThreads.nodes)
  end
end

---@param thread_id string
---@param operation fun(done: fun(): nil): nil
local function enqueue_thread_resolution(thread_id, operation)
  local key = tostring(thread_id)
  local queue = review_thread_resolution_queues[key]
  if not queue then
    queue = { operations = {}, running = false }
    review_thread_resolution_queues[key] = queue
  end
  table.insert(queue.operations, operation)
  if queue.running then
    return
  end

  local function run_next()
    local next_operation = table.remove(queue.operations, 1)
    if not next_operation then
      queue.running = false
      review_thread_resolution_queues[key] = nil
      return
    end
    local done_called = false
    next_operation(function()
      if done_called then
        return
      end
      done_called = true
      run_next()
    end)
  end

  queue.running = true
  run_next()
end

local function update_thread_resolution(command_name, response_key, resolved)
  local buffer = utils.get_current_buffer()
  if not buffer then
    return
  end

  local thread_metadata = buffer:get_thread_at_cursor()
  if not thread_metadata then
    return
  end

  local thread_id = thread_metadata.threadId
  local originating_review = reviews.get_current_review()
  enqueue_thread_resolution(thread_id, function(done)
    local query = graphql(command_name, thread_id)
    local settle_thread_mutation = begin_review_thread_mutation(originating_review)
    local function finish()
      if settle_thread_mutation then
        settle_thread_mutation()
      end
      done()
    end
    gh.api.graphql {
      f = { query = query },
      opts = {
        cb = gh.create_callback {
          success = function(output)
            local success, err = pcall(function()
              local response = vim.json.decode(output)
              local thread = response.data[response_key].thread
              update_review_thread_header(buffer, thread, thread_id, originating_review)
            end)
            finish()
            if not success then
              error(err)
            end
          end,
          failure = function(message)
            finish()
            utils.error(message)
          end,
        },
      },
    }
  end)
end

function M.resolve_thread()
  update_thread_resolution("resolve_review_thread_mutation", "resolveReviewThread", true)
end

function M.unresolve_thread()
  update_thread_resolution("unresolve_review_thread_mutation", "unresolveReviewThread", false)
end

---@param state "OPEN"|"CLOSED"
function M.change_state(state)
  local buffer = utils.get_current_buffer()

  if not buffer then
    return
  end

  if not state then
    utils.error "Missing argument: state"
    return
  end

  local node = buffer:isIssue() and buffer:issue() or buffer:pullRequest()
  local id = node.id
  local query, jq, desired_state, fields
  if buffer:isIssue() and state == "CLOSED" then
    query = mutations.update_issue_state
    desired_state = state
    jq = ".data.updateIssue.issue"
    fields = { id = id, state = state }
  elseif buffer:isIssue() and state == "OPEN" then
    query = mutations.reopen_issue
    desired_state = "OPEN"
    jq = ".data.reopenIssue.issue"
    fields = { issueId = id }
  elseif buffer:isIssue() then
    query = mutations.close_issue
    desired_state = "CLOSED"
    jq = ".data.closeIssue.issue"
    fields = { issueId = id, stateReason = state }
  elseif buffer:isPullRequest() then
    query = mutations.update_pull_request_state
    desired_state = state
    jq = ".data.updatePullRequest.pullRequest"
    fields = { pullRequestId = id, state = state }
  end

  local function update_state(output)
    local obj = vim.json.decode(output)
    local new_state = obj.state

    if desired_state ~= new_state then
      return
    end

    node.state = new_state

    local updated_state = utils.get_displayed_state(buffer:isIssue(), new_state, obj.stateReason)
    writers.write_state(buffer.bufnr, updated_state:upper(), buffer.number)
    writers.write_details(buffer.bufnr, obj, true)
    local kind = buffer:isIssue() and "Issue" or "Pull Request"
    utils.info(kind .. " state changed to: " .. updated_state)
  end

  local function submit_state_change()
    gh.api.graphql {
      query = query,
      jq = jq,
      fields = fields,
      opts = {
        cb = gh.create_callback { success = update_state },
      },
    }
  end

  submit_state_change()
end

function M.reference_in_new_issue()
  context.on_comment_in_buffer(function(comment, buffer)
    -- Use savedBody (last synced) for the comment content
    local comment_body = comment.savedBody or comment.body or ""

    -- Title defaults to the first non-blank line of the comment body
    local base_title = ""
    for line in comment_body:gmatch "[^\n]+" do
      local trimmed = vim.trim(line)
      if trimmed ~= "" then
        base_title = trimmed
        break
      end
    end

    -- Fetch comment URL and author in one query, then open the new issue form
    gh.api.graphql {
      query = queries.comment_url,
      f = { id = comment.id },
      jq = ".data.node",
      opts = {
        hostname = buffer.hostname,
        scope = { repo = buffer.repo },
        cb = gh.create_callback {
          success = function(output)
            local node = vim.json.decode(output)
            local url = node and node.url or ""
            local author = node and node.author and node.author.login or ""

            -- Build body: full comment body + attribution footer
            local attribution = string.format("_Originally posted by @%s in %s_", author, url)
            local base_body = comment_body .. "\n\n" .. attribution

            M.save_issue {
              repo = buffer.repo,
              base_title = base_title,
              base_body = base_body,
            }
          end,
        },
      },
    }
  end)()
end

function M.create_issue(repo)
  local buffer = utils.get_current_buffer()
  if not repo then
    if buffer and buffer.repo then
      repo = buffer.repo
    else
      repo = utils.get_remote_name()
    end
  end

  if not repo then
    utils.error "Cant find repo name"
    return
  end

  local templates = utils.get_repo_templates(repo)
  if not utils.is_blank(templates) and #templates.issueTemplates > 0 then
    require("octo.picker").issue_templates(templates.issueTemplates, function(selected)
      M.save_issue {
        repo = repo,
        base_title = selected.title,
        base_body = selected.body,
      }
    end)
  else
    M.save_issue {
      repo = repo,
      base_title = "",
      base_body = "",
    }
  end
end

---@class SaveIssueOpts
---@field repo string
---@field base_title string
---@field base_body? string

---@param opts SaveIssueOpts
function M.save_issue(opts)
  vim.fn.inputsave()
  local title = vim.fn.input(string.format("Creating issue in %s. Enter title: ", opts.repo), opts.base_title)
  vim.fn.inputrestore()

  local body
  if utils.is_blank(opts.base_body) then
    local choice = vim.fn.confirm(
      "Do you want to use the content of the current buffer as the body for the new issue?",
      "&Yes\n&No\n&Cancel",
      2
    )
    if choice == 1 then
      local lines = vim.api.nvim_buf_get_lines(0, 0, -1, true)
      body = utils.escape_char(utils.trim(table.concat(lines, "\n")))
    else
      body = constants.NO_BODY_MSG
    end
  else
    body = utils.escape_char(opts.base_body)
    -- TODO: let the user edit the template before submitting
  end

  gh.api.graphql {
    query = mutations.create_issue,
    jq = ".data.createIssue.issue",
    F = { input = { repositoryId = utils.get_repo_id(opts.repo), title = title, body = body } },
    opts = {
      cb = gh.create_callback {
        success = function(output)
          require("octo").create_buffer("issue", vim.json.decode(output), opts.repo, true, nil)
          vim.fn.execute "normal! Gk"
          vim.fn.execute "startinsert"
        end,
      },
    },
  }
end

function M.create_pr(is_draft)
  is_draft = "draft" == is_draft and true or false
  local conf = config.values
  local select = conf.pull_requests.always_select_remote_on_create or false

  local repo
  if select then
    local remotes = utils.get_all_remotes()
    local remote_entries = { "Select base repo," }
    for idx, remote in ipairs(remotes) do
      table.insert(remote_entries, idx .. ". " .. remote.repo)
    end
    local remote_idx = vim.fn.inputlist(remote_entries)
    if remote_idx < 1 then
      utils.error "Aborting PR creation"
      return
    elseif remote_idx > #remotes then
      utils.error "Invalid index."
      return
    end
    repo = remotes[remote_idx].repo
  else
    -- Override the precedence of get_remote, because otherwise upstream is selected
    -- and the check if the local branch creates on the repo fails.
    repo = utils.get_remote_name { "origin" }
    if not repo then
      repo = utils.get_remote_name()
    end
    if not repo then
      utils.error "Cant find repo name"
      return
    end
  end

  -- get repo info
  local info = utils.get_repo_info(repo)

  -- repo candidates = self + parent (in case of fork)
  local repo_candidates_entries = { "Select target repo", "1. " .. repo }
  local repo_candidates = { repo }
  if info.isFork then
    table.insert(repo_candidates_entries, "2. " .. info.parent.nameWithOwner)
    table.insert(repo_candidates, info.parent.nameWithOwner)
  end

  -- get current local branch
  local cmd = "git rev-parse --abbrev-ref HEAD"
  local local_branch = string.gsub(vim.fn.system(cmd), "%s+", "")

  -- get remote branches
  if
    info == nil
    or info.refs == nil
    or info.refs.nodes == nil
    or info == vim.NIL
    or info.refs == vim.NIL
    or info.refs.nodes == vim.NIL
  then
    utils.error "Cannot grab remote branches"
    return
  end
  local remote_branches = info.refs.nodes

  local remote_branch_exists = false
  for _, remote_branch in ipairs(remote_branches) do
    if local_branch == remote_branch.name then
      remote_branch_exists = true
    end
  end
  local remote_branch = local_branch
  if not remote_branch_exists then
    local choice =
      vim.fn.confirm("Remote branch '" .. local_branch .. "' does not exist. Push local one?", "&Yes\n&No\n&Cancel", 2)
    if choice == 1 then
      local remote = "origin"
      remote_branch = vim.fn.input {
        prompt = "Enter remote branch name: ",
        default = local_branch,
        highlight = function(input)
          return { { 0, #input, "String" } }
        end,
      }
      utils.info(string.format("Pushing '%s' to '%s:%s' ...", local_branch, remote, remote_branch))
      local _, stderr = git.run { "push", remote, local_branch .. ":" .. remote_branch }
      if not utils.is_blank(stderr) then
        utils.error(stderr)
      end
    else
      utils.error "Aborting PR creation"
      return
    end
  end

  local templates = utils.get_repo_templates(repo)
  local base_body = ""
  if not utils.is_blank(templates) and #templates.pullRequestTemplates > 0 then
    base_body = templates.pullRequestTemplates[1].body
  end
  M.save_pr {
    repo = repo,
    base_title = "",
    base_body = base_body,
    candidates = repo_candidates,
    candidate_entries = repo_candidates_entries,
    is_draft = is_draft,
    info = info,
    remote_branch = remote_branch,
  }
end

function M.save_pr(opts)
  vim.fn.inputsave()
  local repo_idx = 1
  if #opts.candidates > 1 then
    repo_idx = vim.fn.inputlist(opts.candidate_entries)
  end

  local conf = config.values
  local use_branch_name_as_title = conf.pull_requests.use_branch_name_as_title or false
  -- title and body
  local title, body
  local last_commit = string.gsub(vim.fn.system "git log -1 --pretty=%B", "%s+$", "")
  local last_commit_lines = vim.split(last_commit, "\n")
  if #last_commit_lines >= 1 then
    title = last_commit_lines[1]
  end
  if use_branch_name_as_title then
    title = opts.remote_branch
  end
  if #last_commit_lines > 1 then
    if utils.is_blank(last_commit_lines[2]) and #last_commit_lines > 2 then
      body = table.concat(vim.list_slice(last_commit_lines, 3, #last_commit_lines), "\n")
    else
      body = table.concat(vim.list_slice(last_commit_lines, 2, #last_commit_lines), "\n")
    end
  end
  if not utils.is_blank(opts.base_body) then
    body = opts.base_body
    --TODO: append last commit?
    -- TODO: let the use edit the body
  end

  -- title
  title = vim.fn.input {
    prompt = "Enter title: ",
    default = title,
    highlight = function(input)
      return { { 0, #input, "String" } }
    end,
  }

  -- The name of the branch you want your changes pulled into. This should be an existing branch on the current repository.
  -- You cannot update the base branch on a pull request to point to another repository.
  -- get repo default branch
  local default_branch = opts.info.defaultBranchRef.name
  local base_ref_name = vim.fn.input {
    prompt = "Enter BASE branch: ",
    default = default_branch,
    highlight = function(input)
      return { { 0, #input, "String" } }
    end,
  }
  -- The name of the branch where your changes are implemented. For cross-repository pull requests in the same network,
  -- namespace head_ref_name with a user like this: username:branch.
  local head_ref_name = vim.fn.input {
    prompt = "Enter HEAD branch: ",
    default = opts.remote_branch,
    highlight = function(input)
      return { { 0, #input, "String" } }
    end,
  }
  if opts.info.isFork and utils.repos_equal(opts.candidates[repo_idx], opts.info.parent.nameWithOwner) then
    head_ref_name = vim.g.octo_viewer .. ":" .. head_ref_name
  end
  vim.fn.inputrestore()

  local repo_id = utils.get_repo_id(opts.candidates[repo_idx])
  local choice = vim.fn.confirm("Create PR?", "&Yes\n&No\n&Cancel", 2)
  if choice == 1 then
    gh.api.graphql {
      query = mutations.create_pr,
      F = {
        input = {
          repositoryId = repo_id,
          baseRefName = base_ref_name,
          headRefName = head_ref_name,
          title = title and title or "",
          body = body and body or "",
          draft = opts.is_draft,
        },
      },
      jq = ".data.createPullRequest.pullRequest",
      opts = {
        cb = gh.create_callback {
          success = function(output)
            local pr = vim.json.decode(output)
            utils.info(string.format("#%d - `%s` created successfully", pr.number, pr.title))
            require("octo").create_buffer("pull", pr, opts.repo, true, nil)
          end,
        },
      },
    }
  end
end

--- @class PRReadyOpts
--- @field pr octo.PullRequest The PR
--- @field bufnr integer Buffer number
--- @field undo boolean Whether to undo from ready to draft

--- Change PR state to ready for review or draft
--- @param opts PRReadyOpts
function M.gh_pr_ready(opts)
  gh.pr.ready {
    opts.pr.number,
    repo = opts.pr.baseRepository.nameWithOwner,
    undo = opts.undo,
    opts = {
      cb = gh.create_callback {
        -- There seems to be something wrong with the CLI output. It comes back as stderr
        failure = function(output)
          utils.info(output)
          writers.write_state(opts.bufnr)
        end,
        success = utils.error,
      },
    },
  }
end

local parse_checks = function(data)
  local checks = {}
  for _, row in ipairs(data) do
    checks[#checks + 1] = {
      row.name,
      row.bucket,
      row.seconds ~= nil and utils.format_seconds(row.seconds) or "",
      row.link,
    }
  end
  return checks
end

local get_max_lengths = function(data)
  local max_lengths = {}
  if #data == 0 then
    return max_lengths
  end

  -- Initialize max_lengths with zeros for each column
  for col = 1, #data[1] do
    max_lengths[col] = 0
  end

  for _, row in ipairs(data) do
    for col, word in ipairs(row) do
      local word_length = #word
      if word_length > max_lengths[col] then
        max_lengths[col] = word_length
      end
    end
  end
  return max_lengths
end

local format_checks = function(parts)
  local max_lengths = get_max_lengths(parts)

  local lines = {}
  for _, p in pairs(parts) do
    local line = {}
    for i, pp in pairs(p) do
      table.insert(line, pp .. (" "):rep(max_lengths[i] - #pp))
    end
    table.insert(lines, table.concat(line, "  "))
  end
  return lines
end

---@param buffer OctoBuffer
function M.pr_checks(buffer)
  local mappings = require("octo.config").values.mappings.runs

  local function show_checks(data)
    data = vim.json.decode(data)

    for _, row in ipairs(data) do
      if row.bucket == "pending" or row.bucket == "skipped" or row.completedAt == "0001-01-01T00:00:00Z" then
        row.seconds = nil
      else
        row.seconds = utils.seconds_between(row.startedAt, row.completedAt)
      end

      row.name = string.gsub(row.name, "\n", " ")
    end

    local parts = parse_checks(data)
    local lines = format_checks(parts)
    local _, wbufnr = window.create_centered_float {
      header = "Checks",
      content = lines,
      enter = true,
    }

    vim.api.nvim_buf_set_keymap(wbufnr, "n", "<CR>", "", {
      noremap = true,
      silent = true,
      callback = function()
        local line_number = vim.api.nvim_win_get_cursor(0)[1]
        local url = data[line_number].link
        local run_id = string.match(url, "runs/(%d+)")

        if not run_id then
          utils.error(
            "Cannot find workflow run id. Consider opening in the browser with " .. mappings.open_in_browser.lhs
          )
          return
        end

        local workflow = require "octo.workflow_runs"
        workflow.render { id = run_id, repo = buffer.repo, hostname = buffer.hostname }
      end,
    })

    vim.api.nvim_buf_set_keymap(wbufnr, "n", mappings.open_in_browser.lhs, "", {
      noremap = true,
      silent = true,
      callback = function()
        local line_number = vim.api.nvim_win_get_cursor(0)[1]
        local url = data[line_number].link
        navigation.open_in_browser_raw(url)
      end,
    })

    vim.api.nvim_buf_set_keymap(wbufnr, "n", mappings.rerun.lhs, "", {
      noremap = true,
      silent = true,
      callback = function()
        local line_number = vim.api.nvim_win_get_cursor(0)[1]
        local url = data[line_number].link
        local job_id = string.match(url, "job/(%d+)$")
        if not job_id then
          utils.error "Cannot find check run id"
          return
        end
        gh.run.rerun {
          job = job_id,
          opts = {
            cb = gh.create_callback {
              success = function()
                utils.info("Rerunning job for " .. data[line_number].name)
              end,
            },
          },
        }
      end,
    })

    for i, l in ipairs(data) do
      local color_line = function(color)
        vim.api.nvim_buf_add_highlight(wbufnr, -1, color, i - 1, 0, -1)
      end

      if l.bucket == "pass" then
        color_line "OctoPassingTest"
      elseif l.bucket == "fail" then
        color_line "OctoFailingTest"
      elseif l.bucket == "pending" then
        color_line "OctoPendingTest"
      end
    end

    vim.bo[wbufnr].modifiable = false
  end

  gh.pr.checks {
    buffer.number,
    repo = buffer.repo,
    json = "name,bucket,startedAt,completedAt,link",
    opts = {
      hostname = buffer.hostname,
      cb = gh.create_callback {
        success = show_checks,
      },
    },
  }
end

function M.merge_pr(...)
  local buffer = utils.get_current_buffer()
  if not buffer or not buffer:isPullRequest() then
    return
  end

  local node = buffer:pullRequest()

  local opts = {
    buffer.number,
    repo = node.baseRepository.nameWithOwner,
  }

  local params = table.pack(...)
  local conf = config.values

  local merge_method = conf.default_merge_method
  for _, param in ipairs(params) do
    if utils.merge_method_to_flag[param] then
      merge_method = param
      break
    end
  end
  opts[merge_method] = true

  local delete_branch = conf.default_delete_branch
  for _, param in ipairs(params) do
    if param == "delete" then
      delete_branch = true
    end
    if param == "nodelete" then
      delete_branch = false
    end
  end
  opts["delete-branch"] = delete_branch

  for _, param in ipairs(params) do
    if utils.merge_queue_to_flag[param] then
      opts["auto"] = true
    end
  end

  opts.opts = {
    cb = function(output, stderr, exit_code)
      local log = exit_code == 0 and utils.info or utils.error
      log(output .. " " .. stderr)
      writers.write_state(buffer.bufnr)
    end,
  }

  gh.pr.merge(opts)
end

---Host to spell out in a URI, nil when a host-less URI already implies it.
---@param hostname string?
---@return string?
local function get_uri_hostname(hostname)
  if hostname and hostname:lower() ~= utils.get_default_host():lower() then
    return hostname
  end
end

---@param number integer
---@param repo string
---@param hostname string? GitHub Enterprise hostname, nil for github.com
local function edit_pull_request_diff(number, repo, hostname)
  local diff_uri
  if hostname then
    diff_uri = string.format("octo://%s/%s/pull/%s/diff", hostname, repo, number)
  else
    diff_uri = utils.get_pull_request_diff_uri(number, repo)
  end
  utils.open_name("edit", diff_uri)
end

function M.show_pr_diff()
  local buffer = utils.get_current_buffer()
  if not buffer or (not buffer:isPullRequest() and not buffer:isPullRequestDiff()) then
    -- Not in a pull request buffer, fall back to the current branch's pr
    utils.get_pull_request_for_current_branch(function(pr)
      edit_pull_request_diff(pr.number, pr.repo, get_uri_hostname(pr.hostname))
    end)
    return
  end

  local number = buffer.number
  if not number and buffer:isPullRequest() then
    number = buffer:pullRequest().number
  end

  local hostname = get_hostname_from_uri(buffer.bufnr) or get_uri_hostname(buffer.hostname)
  edit_pull_request_diff(number, buffer.repo, hostname)
end

local function get_reaction_info(buffer)
  local comment = buffer:get_comment_at_cursor()
  if comment then
    return comment.reactionGroups, comment.id
  elseif buffer:isIssue() or buffer:isPullRequest() or buffer:isDiscussion() then
    return buffer.bodyMetadata.reactionGroups, buffer.node.id
  end
end

function M.mark(opts)
  opts = opts or {}

  local buffer = utils.get_current_buffer()
  if not buffer or not buffer:isDiscussion() then
    utils.error "Not a discussion buffer"
    return
  end

  local comment = buffer:get_comment_at_cursor()

  if not comment then
    return
  end

  gh.api.graphql {
    query = opts.undo and mutations.unmark_answer or mutations.mark_answer,
    f = { id = comment.id },
    opts = {
      cb = gh.create_callback {
        success = function(_)
          -- TODO: Update the buffer to reflect the changes
          local msg = opts.undo and "unmarked" or "marked"
          utils.info("Comment " .. msg)
        end,
      },
    },
  }
end

function M.reaction_action(reaction)
  local buffer = utils.get_current_buffer()
  if not buffer then
    return
  end

  -- normalize reactions
  reaction = reaction:upper()
  if reaction == "+1" then
    reaction = "THUMBS_UP"
  elseif reaction == "-1" then
    reaction = "THUMBS_DOWN"
  elseif reaction == "PARTY" or reaction == "TADA" then
    reaction = "HOORAY"
  end

  local reaction_groups, id = get_reaction_info(buffer)
  if not reaction_groups or not id then
    return
  end

  local bufnr = buffer.bufnr
  local action
  for _, reaction_group in ipairs(reaction_groups) do
    if reaction_group.content == reaction and reaction_group.viewerHasReacted then
      action = "remove"
      break
    elseif reaction_group.content == reaction and not reaction_group.viewerHasReacted then
      action = "add"
      break
    end
  end
  if action ~= "add" and action ~= "remove" then
    return
  end

  -- add/delete reaction
  local query = graphql(action .. "_reaction_mutation", id, reaction)
  gh.api.graphql {
    f = { query = query },
    opts = {
      cb = gh.create_callback {
        success = function(output)
          local resp = vim.json.decode(output)
          if action == "add" then
            reaction_groups = resp.data.addReaction.subject.reactionGroups
          elseif action == "remove" then
            reaction_groups = resp.data.removeReaction.subject.reactionGroups
          end

          local buffers = _G.octo_buffers
          local current_buffer = buffers and buffers[bufnr] or nil
          if not current_buffer then
            return
          end
          local metadata = current_buffer:get_reaction_metadata(id)
          if not metadata then
            return
          end
          local has_reaction_line = metadata.reactionLine ~= nil
          local reaction_line = get_live_reaction_line(bufnr, metadata)
          if not reaction_line then
            return
          end
          local was_modified = vim.bo[bufnr].modified
          local has_reactions = utils.count_reactions(reaction_groups) > 0
          if action == "remove" and not has_reactions and has_reaction_line then
            vim.api.nvim_buf_set_lines(bufnr, reaction_line - 1, reaction_line + 1, false, {})
            vim.api.nvim_buf_clear_namespace(
              bufnr,
              constants.OCTO_REACTIONS_VT_NS,
              reaction_line - 1,
              reaction_line + 1
            )
          elseif action == "add" and not has_reaction_line then
            local timeline_line = current_buffer:get_timeline_start_line()
            vim.api.nvim_buf_set_lines(bufnr, reaction_line - 1, reaction_line - 1, false, { "", "" })
            if id == current_buffer.node.id and timeline_line == reaction_line then
              current_buffer:shift_timeline_start(2)
            end
          end
          current_buffer:update_reactions_for_target(id, reaction_groups, reaction_line)
          if has_reactions then
            writers.write_reactions(bufnr, reaction_groups, reaction_line)
          end
          current_buffer:update_metadata()
          if not was_modified then
            vim.bo[bufnr].modified = false
          end
        end,
      },
    },
  }
end

function M.set_project_v2_card()
  local buffer = utils.get_current_buffer()
  if not buffer then
    return
  end

  -- show column selection picker
  picker.project_columns_v2(function(project_id, field_id, value)
    local node = buffer:isIssue() and buffer:issue() or buffer:pullRequest()
    -- add new card
    local add_query = graphql("add_project_v2_item_mutation", node.id, project_id)
    gh.api.graphql {
      f = { query = add_query },
      opts = {
        cb = gh.create_callback {
          success = function(add_output)
            local resp = vim.json.decode(add_output)
            local update_query = graphql(
              "update_project_v2_item_mutation",
              project_id,
              resp.data.addProjectV2ItemById.item.id,
              field_id,
              value
            )
            gh.api.graphql {
              f = { query = update_query },
              opts = {
                cb = gh.create_callback {
                  success = function()
                    -- TODO do update here
                    -- refresh issue/pr details
                    local hostname = get_hostname_from_buffer(buffer)
                    require("octo").load(buffer.repo, buffer.kind, buffer.number, hostname, function(obj)
                      writers.write_details(buffer.bufnr, obj, true)
                      node.projectCards = obj.projectCards
                    end)
                  end,
                },
              },
            }
          end,
        },
      },
    }
  end)
end

function M.remove_project_v2_card()
  local buffer = utils.get_current_buffer()
  if not buffer then
    return
  end

  -- show card selection picker
  picker.project_cards_v2(function(project_id, item_id)
    local node = buffer:isIssue() and buffer:issue() or buffer:pullRequest()
    -- delete card
    local query = graphql("delete_project_v2_item_mutation", project_id, item_id)
    gh.api.graphql {
      f = { query = query },
      opts = {
        cb = gh.create_callback {
          success = function()
            -- refresh issue/pr details
            local hostname = get_hostname_from_buffer(buffer)
            require("octo").load(buffer.repo, buffer.kind, buffer.number, hostname, function(obj)
              node.projectCards = obj.projectCards
              writers.write_details(buffer.bufnr, obj, true)
            end)
          end,
        },
      },
    }
  end)
end

function M.reload(opts)
  require("octo").load_buffer(opts)
end

function M.random_hex_color()
  local chars = { "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "A", "B", "C", "D", "E", "F" }
  math.randomseed(os.time())
  local color = {}
  for _ = 1, 6 do
    table.insert(color, chars[math.random(1, 16)])
  end
  return table.concat(color, "")
end

function M.create_label(label)
  local repo = utils.get_remote_name()
  if repo == nil then
    utils.error "Cannot find repo name"
    return
  end

  local repo_id = utils.get_repo_id(repo)

  local name, color, description
  if label then
    name = label
    color = M.random_hex_color()
    description = ""
  else
    vim.fn.inputsave()
    name = vim.fn.input(string.format("Creating label for %s. Enter title: ", repo))
    color = vim.fn.input "Enter color (RGB): "
    description = vim.fn.input "Enter description: "
    vim.fn.inputrestore()
    if color == "" then
      color = M.random_hex_color()
    end
    color = string.gsub(color, "#", "")
  end

  local query = graphql("create_label_mutation", repo_id, name, description, color)
  gh.api.graphql {
    query = query,
    jq = ".data.createLabel.label.name",
    opts = {
      cb = gh.create_callback {
        success = function(label_name)
          utils.info("Created label: " .. label_name)
        end,
      },
    },
  }
end

local function format(str)
  return string.format('"%s"', str)
end

local function create_list(values, fmt)
  if type(values) == "string" then
    return fmt(values)
  end

  local formatted_values = {}
  for _, value in ipairs(values) do
    table.insert(formatted_values, fmt(value))
  end
  return "[" .. table.concat(formatted_values, ", ") .. "]"
end

local function label_action(opts)
  local label = opts.label

  local buffer = utils.get_current_buffer()
  if not buffer then
    return
  end

  local iid = buffer.node.id
  if not iid then
    utils.error "Cannot get issue/pr/discussion id"
  end

  local function cb(labels)
    local label_ids = {}
    for _, lbl in ipairs(labels) do
      table.insert(label_ids, lbl.id)
    end

    local function refresh_details()
      local hostname = get_hostname_from_buffer(buffer)
      require("octo").load(buffer.repo, buffer.kind, buffer.number, hostname, function(obj)
        if buffer:isDiscussion() then
          writers.write_discussion_details(buffer.bufnr, obj)
        else
          writers.write_details(buffer.bufnr, obj, true)
        end
      end)
    end

    local query = graphql(opts.query_name, iid, create_list(label_ids, format))
    gh.api.graphql {
      query = query,
      opts = {
        cb = gh.create_callback {
          success = refresh_details,
        },
      },
    }
  end

  if label then
    local label_id = utils.get_label_id(label)
    if label_id then
      cb { { id = label_id } }
    else
      utils.error("Cannot find label: " .. label)
    end
  else
    opts.labels {
      repo = buffer.owner .. "/" .. buffer.name,
      cb = cb,
    }
  end
end

function M.add_label(label)
  return label_action {
    query_name = "add_labels_mutation",
    label = label,
    labels = picker.labels,
  }
end

function M.remove_label(label)
  return label_action {
    query_name = "remove_labels_mutation",
    label = label,
    labels = picker.assigned_labels,
  }
end

---@param subject "assignee"|"reviewer"
---@param logins? string[]
function M.add_user(subject, logins)
  local buffer = utils.get_current_buffer()
  if not buffer then
    utils.error "No Octo buffer"
    return
  end

  local iid = buffer.node.id
  if not iid then
    utils.error "Cannot get issue/pr id"
  end

  ---@param user_ids string[]
  local function cb(user_ids)
    local query ---@type string
    if subject == "assignee" then
      query = mutations.add_assignees
    elseif subject == "reviewer" then
      query = mutations.request_reviews
    else
      utils.error "Invalid user type"
      return
    end
    gh.api.graphql {
      paginate = true,
      query = query,
      F = {
        user_ids = user_ids,
        object_id = iid,
      },
      opts = {
        cb = gh.create_callback {
          success = function()
            -- refresh issue/pr details
            local hostname = get_hostname_from_buffer(buffer)
            require("octo").load(buffer.repo, buffer.kind, buffer.number, hostname, function(obj)
              writers.write_details(buffer.bufnr, obj, true)
              vim.cmd [[stopinsert]]
            end)
          end,
        },
      },
    }
  end
  if logins and #logins > 0 then
    local user_ids = {} ---@type string[]
    for _, user in ipairs(logins) do
      local user_id = utils.get_user_id(user)
      if user_id then
        user_ids[#user_ids + 1] = user_id
      else
        utils.error("User " .. user .. " not found")
        return
      end
    end
    cb(user_ids)
  else
    picker.users(function(user_id)
      cb { user_id }
    end)
  end
end

function M.remove_user(subject, login)
  if subject == "assignee" then
    M.remove_assignee(login)
  elseif subject == "reviewer" then
    M.remove_reviewer(login)
  else
    utils.error("Remove user not implemented for: " .. subject)
  end
end

function M.remove_assignee(login)
  local buffer = utils.get_current_buffer()
  if not buffer then
    return
  end

  local iid = buffer.node.id
  if not iid then
    utils.error "Cannot get issue/pr id"
  end

  local function cb(user_id)
    local query = graphql("remove_assignees_mutation", iid, user_id)
    gh.api.graphql {
      f = { query = query },
      opts = {
        cb = gh.create_callback {
          success = function()
            -- refresh issue/pr details
            local hostname = get_hostname_from_buffer(buffer)
            require("octo").load(buffer.repo, buffer.kind, buffer.number, hostname, function(obj)
              writers.write_details(buffer.bufnr, obj, true)
            end)
          end,
        },
      },
    }
  end
  if login then
    local user_id = utils.get_user_id(login)
    if user_id then
      cb(user_id)
    else
      utils.error "User not found"
    end
  else
    picker.assignees(cb)
  end
end

function M.remove_reviewer(login)
  local buffer = utils.get_current_buffer()
  if not buffer then
    utils.error "No buffer found"
    return
  end

  if not buffer:isPullRequest() then
    utils.error "Not a pull request buffer"
    return
  end

  local function cb(reviewer_login)
    gh.pr.edit {
      buffer.number,
      remove_reviewer = reviewer_login,
      opts = {
        cb = gh.create_callback {
          success = function()
            local hostname = get_hostname_from_buffer(buffer)
            require("octo").load(buffer.repo, buffer.kind, buffer.number, hostname, function(obj)
              writers.write_details(buffer.bufnr, obj, true)
            end)
          end,
        },
      },
    }
  end

  if login then
    cb(login)
  else
    -- TODO: Implement reviewer picker when available
    utils.error "Reviewer picker not yet implemented. Please provide a login."
  end
end

function M.copy_url()
  local buffer = utils.get_current_buffer()
  local url

  if buffer then
    url = buffer.node.url
  else
    url = utils.get_remote_url()
  end

  utils.copy_url(url)
end

M.copy_sha = context.within_pr(function(buffer)
  local sha = buffer:pullRequest().headRefOid
  if not sha then
    utils.error "No SHA found"
    return
  end

  utils.copy_sha(sha)
end)

function M.actions()
  local flattened_actions = {}

  for object, commands in pairs(M.commands) do
    if object ~= "actions" then
      if type(commands) == "table" then
        for name, fun in pairs(commands) do
          table.insert(flattened_actions, {
            object = object,
            name = name,
            fun = fun,
          })
        end
      end
    end
  end

  picker.actions(flattened_actions)
end

function M.search(...)
  local args = table.pack(...)
  local prompt = table.concat(args, " ")

  local type = "ISSUE"
  local static = nil

  if string.match(prompt, "is:discussion") then
    type = "DISCUSSION"
    prompt = string.gsub(prompt, "is:discussion", "")
  elseif string.match(prompt, "is:repository") then
    type = "REPOSITORY"
    prompt = string.gsub(prompt, "is:repository", "")
  end

  if string.match(prompt, "static:true") then
    static = true
    prompt = string.gsub(prompt, "%s*static:true%s*", "")
  elseif string.match(prompt, "static:false") then
    static = false
    prompt = string.gsub(prompt, "%s*static:false%s*", "")
  end

  picker.search { prompt = prompt, type = type, static = static }
end

--- @class PinIssueOpts
--- @field add boolean Whether to pin or unpin the issue
--- @field obj table The issue object

--- Pin or unpin an issue
--- @param opts PinIssueOpts
function M.pin_issue(opts)
  local query_info = opts.add
      and {
        query = mutations.pin_issue,
        jq = ".data.pinIssue.issue.id",
        error = "pin",
        success = "Pinned",
      }
    or {
      query = mutations.unpin_issue,
      jq = ".data.unpinIssue.issue.id",
      error = "unpin",
      success = "Unpinned",
    }
  gh.api.graphql {
    query = query_info.query,
    F = { issue_id = opts.obj.id },
    jq = query_info.jq,
    opts = {
      cb = gh.create_callback {
        success = function(id)
          if id ~= opts.obj.id then
            utils.error("Failed to " .. query_info.error .. " issue")
            return
          end

          utils.info(query_info.success .. " issue")
        end,
      },
    },
  }
end

M.delete_branch = context.within_pr(function(buffer)
  local pr = buffer:pullRequest()
  if utils.is_blank(pr.headRef) then
    utils.error "Branch is already deleted"
    return
  end

  if pr.state == "OPEN" then
    local choice = vim.fn.confirm(
      "The PR is still open. Are you sure you want to delete the branch and close the PR?",
      "&Yes\n&No",
      2
    )
    if choice ~= 1 then
      utils.info "Aborting branch deletion"
      return
    end
  end

  gh.api.graphql {
    query = mutations.delete_branch,
    F = { branchRef = pr.headRef.id },
    opts = {
      cb = gh.create_callback {
        success = function(_)
          utils.info("Deleted branch " .. pr.headRefName)
        end,
      },
    },
  }
end)

return M
