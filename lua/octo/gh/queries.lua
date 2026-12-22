local fragments = require "octo.gh.fragments"
local config = require "octo.config"

local M = { is_setup = false }

---@class octo.PageInfo
---@field endCursor string
---@field hasNextPage boolean
---@field hasPreviousPage boolean
---@field startCursor string

---@alias octo.SubscriptionState "SUBSCRIBED"|"UNSUBSCRIBED"|"IGNORED"

M.setup = function()
  ---@class octo.queries.PendingReviewThreads
  ---@field data {
  ---  repository: {
  ---    pullRequest: {
  ---      reviews: {
  ---        nodes: {
  ---          id: string,
  ---          viewerDidAuthor: boolean,
  ---        }[],
  ---      },
  ---      reviewThreads: {
  ---        nodes: octo.ReviewThread[],
  ---      },
  ---    },
  ---  },
  ---}

  -- https://docs.github.com/en/graphql/reference/objects#pullrequestreviewthread
  -- inject: graphql
  M.pending_review_threads = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest (number: $number){
      baseRefOid
      headRefOid
      reviews(first: 100, states: PENDING) {
        nodes {
          id
          viewerDidAuthor
        }
      }
      reviewThreads(last: 100) {
        nodes {
          ...ReviewThreadInformationFragment
          comments(first: 100) {
            nodes {
              ...ReviewThreadCommentFragment
            }
          }
        }
      }
    }
  }
}
]] .. fragments.reaction_groups .. fragments.review_thread_information .. fragments.review_thread_comment

  M.pending_review_status = [[
query($reviewId: ID!) {
  node(id: $reviewId) {
    ... on PullRequestReview {
      id
      state
    }
  }
}
]]

  ---@class octo.ReviewThread : octo.ReviewThreadInformationFragment
  --- @field comments {
  ---   nodes: octo.ReviewThreadCommentFragment[],
  ---   pageInfo: octo.PageInfo,
  --- }

  ---@class octo.queries.ReviewThreads
  ---@field data {
  ---  repository: {
  ---    pullRequest: {
  ---      reviewThreads: {
  ---        nodes: octo.ReviewThread[],
  ---        pageInfo: octo.PageInfo,
  ---      },
  ---    },
  ---  },
  ---}

  -- https://docs.github.com/en/free-pro-team@latest/graphql/reference/objects#pullrequestreviewthread
  M.review_threads = [[
query($owner: String!, $name: String!, $number: Int!, $beforeCursor: String, $endCursor: String) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      baseRefOid
      headRefOid
      reviewThreads(last:100, before:$beforeCursor) {
        nodes {
          ...ReviewThreadInformationFragment
          comments(first: 100, after: $endCursor) {
            nodes {
              ...ReviewThreadCommentFragment
            }
            pageInfo {
              hasNextPage
              endCursor
            }
          }
        }
        pageInfo {
          hasPreviousPage
          hasNextPage
          startCursor
          endCursor
        }
      }
    }
  }
}
]] .. fragments.reaction_groups .. fragments.review_thread_information .. fragments.review_thread_comment

  ---@alias octo.MergeStateStatus "DIRTY"|"UNKNOWN"|"BLOCKED"|"BEHIND"|"DRAFT"|"UNSTABLE"|"HAS_HOOKS"|"CLEAN"
  ---@alias octo.MergeableState "MERGEABLE"|"CONFLICTING"|"UNKNOWN"
  ---@alias octo.StatusState "EXPECTED"|"ERROR"|"FAILURE"|"PENDING"|"SUCCESS"

  ---@class octo.CheckRunContext
  ---@field __typename "CheckRun"
  ---@field name string
  ---@field conclusion string?
  ---@field status string
  ---@field isRequired boolean

  ---@class octo.StatusContextContext
  ---@field __typename "StatusContext"
  ---@field context string
  ---@field state string
  ---@field isRequired boolean

  ---@alias octo.StatusCheckRollupContext octo.CheckRunContext|octo.StatusContextContext

  ---@class octo.BranchProtectionRule
  ---@field requiredApprovingReviewCount integer
  ---@field requiresApprovingReviews boolean
  ---@field requiresStatusChecks boolean
  ---@field requiredStatusCheckContexts string[]
  ---@field requiresLinearHistory boolean
  ---@field requiresCommitSignatures boolean
  ---@field requiresConversationResolution boolean
  ---@field dismissesStaleReviews boolean
  ---@field requiresCodeOwnerReviews boolean

  ---@alias octo.RuleEnforcement "DISABLED"|"ACTIVE"|"EVALUATE"
  ---@alias octo.RepositoryRulesetTarget "BRANCH"|"TAG"|"PUSH"|"REPOSITORY"
  ---@alias octo.RepositoryRuleType "CREATION"|"UPDATE"|"DELETION"|"REQUIRED_LINEAR_HISTORY"|"MERGE_QUEUE"|"REQUIRED_REVIEW_THREAD_RESOLUTION"|"REQUIRED_DEPLOYMENTS"|"REQUIRED_SIGNATURES"|"PULL_REQUEST"|"REQUIRED_STATUS_CHECKS"|"REQUIRED_WORKFLOW_STATUS_CHECKS"|"NON_FAST_FORWARD"|"AUTHORIZATION"|"TAG"|"MERGE_QUEUE_LOCKED_REF"|"LOCK_BRANCH"|"MAX_REF_UPDATES"|"COMMIT_MESSAGE_PATTERN"|"COMMIT_AUTHOR_EMAIL_PATTERN"|"COMMITTER_EMAIL_PATTERN"|"BRANCH_NAME_PATTERN"|"TAG_NAME_PATTERN"|"FILE_PATH_RESTRICTION"|"MAX_FILE_PATH_LENGTH"|"FILE_EXTENSION_RESTRICTION"|"MAX_FILE_SIZE"|"WORKFLOWS"|"SECRET_SCANNING"|"WORKFLOW_UPDATES"|"CODE_SCANNING"|"COPILOT_CODE_REVIEW"

  ---@class octo.PullRequestRuleParameters
  ---@field requiredApprovingReviewCount integer
  ---@field dismissStaleReviewsOnPush boolean
  ---@field requireCodeOwnerReview boolean
  ---@field requireLastPushApproval boolean
  ---@field requiredReviewThreadResolution boolean

  ---@class octo.RequiredStatusChecksParameters
  ---@field requiredStatusChecks { context: string }[]
  ---@field strictRequiredStatusChecksPolicy boolean

  ---@class octo.RepositoryRule
  ---@field type octo.RepositoryRuleType
  ---@field parameters? octo.PullRequestRuleParameters|octo.RequiredStatusChecksParameters

  ---@class octo.RepositoryRuleset
  ---@field name string
  ---@field enforcement octo.RuleEnforcement
  ---@field target? octo.RepositoryRulesetTarget
  ---@field conditions { refName?: { include: string[], exclude: string[] } }
  ---@field rules? { nodes: octo.RepositoryRule[] }

  ---@class octo.RepositoryRulesetConnection
  ---@field nodes octo.RepositoryRuleset[]

  ---@class octo.PullRequestCommitSummary
  ---@field oid string
  ---@field abbreviatedOid string
  ---@field signature? { isValid: boolean, state: string }

  ---@class octo.PullRequestCommits
  ---@field totalCount integer
  ---@field nodes { commit: octo.PullRequestCommitSummary }[]

  ---@class octo.PullRequestTimelineItemsConnection : octo.fragments.PullRequestTimelineItemsConnection
  ---@field pageInfo octo.PageInfo
  ---@field filteredCount integer

  ---@alias octo.MergeQueueEntryState "QUEUED"|"AWAITING_CHECKS"|"MERGEABLE"|"UNMERGEABLE"|"LOCKED"

  ---https://docs.github.com/en/graphql/reference/objects#mergequeueentry
  ---@class octo.MergeQueueEntry
  ---@field position integer
  ---@field state octo.MergeQueueEntryState
  ---@field enqueuedAt string
  ---@field estimatedTimeToMerge? integer|vim.NIL seconds
  ---@field enqueuer? { login: string }|vim.NIL

  ---@class octo.PullRequest : octo.ReactionGroupsFragment
  ---@field _loadState? "shell"|"complete"
  ---@field id string
  ---@field isDraft boolean
  ---@field number integer
  ---@field state octo.PullRequestState
  ---@field title string
  ---@field body string
  ---@field createdAt string
  ---@field closedAt string
  ---@field updatedAt string
  ---@field url string
  ---@field headRepository { nameWithOwner: string }
  ---@field closingIssuesReferences { totalCount: integer, nodes: octo.fragments.Issue[] }
  ---@field files { nodes: { path: string, viewerViewedState: octo.FileViewedState }[] }
  ---@field merged boolean
  ---@field mergedBy { name: string }|{ login: string }|{ login: string, isViewer: boolean }
  ---@field participants { nodes: { login: string }[] }
  ---@field additions integer
  ---@field deletions integer
  ---@field commits octo.PullRequestCommits
  ---@field changedFiles integer
  ---@field headRefName string
  ---@field headRefOid string
  ---@field headRef? { id: string }
  ---@field baseRefName string
  ---@field baseRefOid string
  ---@field baseRef? { branchProtectionRule?: octo.BranchProtectionRule }
  ---@field baseRepository { name: string, nameWithOwner: string }
  ---@field milestone { title: string, state: string, openIssueCount: number, closedIssueCount: number, progressPercentage: number }
  ---@field author { login: string }
  ---@field authorAssociation string
  ---@field viewerDidAuthor boolean
  ---@field viewerCanUpdate boolean
  ---@field viewerCanSubscribe boolean
  ---@field viewerSubscription octo.SubscriptionState
  ---@field projectItems? octo.fragments.ProjectsV2Connection
  ---@field timelineItems octo.PullRequestTimelineItemsConnection
  ---@field _timelineIncomplete? boolean
  ---@field reviewDecision string
  ---@field latestOpinionatedReviews? { nodes: { state: octo.PullRequestReviewState }[] }
  ---@field reviewThreads { nodes: octo.ReviewThread[] }
  ---@field labels octo.fragments.LabelConnection
  ---@field assignees octo.fragments.AssigneeConnection
  ---@field reviewRequests { totalCount: integer, nodes: { asCodeOwner: boolean, requestedReviewer: { name: string }|{ login: string }|{ login: string, isViewer: boolean } }[] }
  ---@field statusCheckRollup { state: octo.StatusState, contexts?: { nodes: octo.StatusCheckRollupContext[] } }
  ---@field mergeStateStatus octo.MergeStateStatus
  ---@field mergeable octo.MergeableState
  ---@field autoMergeRequest { enabledBy: { login: string }, mergeMethod: string }
  ---@field isMergeQueueEnabled? boolean
  ---@field mergeQueueEntry? octo.MergeQueueEntry|vim.NIL
  ---@field _rulesets? octo.RepositoryRulesetConnection  -- injected from repository-level query data
  ---@field _defaultBranchName? string                    -- injected from repository.defaultBranchRef.name

  -- https://docs.github.com/en/free-pro-team@latest/graphql/reference/objects#pullrequest
  M.pull_request = [[
query PullRequest($endCursor: String, $owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    defaultBranchRef { name }
    rulesets(first: 10, includeParents: true) {
      nodes {
        name
        enforcement
        target
        conditions {
          refName {
            include
            exclude
          }
        }
        rules(first: 25) {
          nodes {
            type
            parameters {
              ... on PullRequestParameters {
                requiredApprovingReviewCount
                dismissStaleReviewsOnPush
                requireCodeOwnerReview
                requireLastPushApproval
                requiredReviewThreadResolution
              }
              ... on RequiredStatusChecksParameters {
                requiredStatusChecks {
                  context
                }
                strictRequiredStatusChecksPolicy
              }
            }
          }
        }
      }
    }
    pullRequest(number: $number) {
      id
      isDraft
      number
      state
      title
      body
      createdAt
      lastEditedAt
      includesCreatedEdit
      closedAt
      updatedAt
      url
      headRepository { nameWithOwner }
      closingIssuesReferences(first: 10) {
        totalCount
        nodes {
          ...IssueFields
        }
      }
      files(first:100) {
        nodes {
          path
          viewerViewedState
        }
      }
      merged
      mergedBy {
        ... on Organization { name }
        ... on Bot { login }
        ... on User {
          login
          isViewer
        }
        ... on Mannequin { login }
      }
      participants(first:10) {
        nodes {
          login
        }
      }
      additions
      deletions
      commits(first: 100) {
        totalCount
        nodes {
          commit {
            oid
            abbreviatedOid
            signature {
              isValid
              state
            }
          }
        }
      }
      changedFiles
      headRefName
      headRef { id }
      headRefOid
      baseRefName
      baseRefOid
      baseRef {
        branchProtectionRule {
          requiredApprovingReviewCount
          requiresApprovingReviews
          requiresStatusChecks
          requiredStatusCheckContexts
          requiresLinearHistory
          requiresCommitSignatures
          requiresConversationResolution
          dismissesStaleReviews
          requiresCodeOwnerReviews
        }
      }
      baseRepository {
        name
        nameWithOwner
      }
      milestone {
        title
        state
        openIssueCount
        closedIssueCount
        progressPercentage
      }
      author {
        login
      }
      authorAssociation
      viewerDidAuthor
      viewerCanUpdate
      viewerCanSubscribe
      viewerSubscription
      ...ReactionGroupsFragment
      %s
      timelineItems(first: 100, after: $endCursor) {
        totalCount
        filteredCount
        pageInfo {
          hasNextPage
          endCursor
        }
        ...PullRequestTimelineItemsConnectionFragment
      }
      reviewDecision
      latestOpinionatedReviews(first: 100) {
        nodes {
          state
        }
      }
      reviewThreads(last:100) {
        nodes {
          ...ReviewThreadInformationFragment
          comments(first: 100) {
            nodes {
              ...ReviewThreadCommentFragment
            }
          }
        }
      }
      labels(first: 20) {
        ...LabelConnectionFragment
      }
      assignees(first: 20) {
        ...AssigneeConnectionFragment
      }
      reviewRequests(first: 20) {
        totalCount
        nodes {
          asCodeOwner
          requestedReviewer {
            ... on User {
              login
              isViewer
            }
            ... on Mannequin { login }
            ... on Bot { login }
            ... on Team { name }
          }
        }
      }
      statusCheckRollup {
        state
        contexts(first: 100) {
          nodes {
            ... on CheckRun {
              __typename
              name
              conclusion
              status
              isRequired(pullRequestNumber: $number)
            }
            ... on StatusContext {
              __typename
              context
              state
              isRequired(pullRequestNumber: $number)
            }
          }
        }
      }
      mergeStateStatus
      mergeable
      autoMergeRequest {
        enabledBy { login }
        mergeMethod
      }
      isMergeQueueEnabled
      mergeQueueEntry {
        position
        state
        enqueuedAt
        estimatedTimeToMerge
        enqueuer { login }
      }
    }
  }
}
]] .. fragments.cross_referenced_event .. fragments.issue .. fragments.pull_request .. fragments.connected_event .. fragments.convert_to_draft_event .. fragments.milestoned_event .. fragments.demilestoned_event .. fragments.reaction_groups .. fragments.label_connection .. fragments.label .. fragments.assignee_connection .. fragments.issue_comment .. fragments.assigned_event .. fragments.unassigned_event .. fragments.labeled_event .. fragments.unlabeled_event .. fragments.closed_event .. fragments.ready_for_review_event .. fragments.reopened_event .. fragments.pull_request_review .. fragments.pull_request_commit .. fragments.review_request_removed_event .. fragments.review_requested_event .. fragments.merged_event .. fragments.renamed_title_event .. fragments.review_dismissed_event .. fragments.pull_request_timeline_items_connection .. fragments.review_thread_information .. fragments.review_thread_comment .. fragments.deployed_event .. fragments.head_ref_deleted_event .. fragments.head_ref_restored_event .. fragments.head_ref_force_pushed_event .. fragments.auto_squash_enabled_event .. fragments.auto_merge_enabled_event .. fragments.auto_merge_disabled_event .. fragments.added_to_merge_queue_event .. fragments.removed_from_merge_queue_event .. fragments.automatic_base_change_succeeded_event .. fragments.base_ref_changed_event .. fragments.comment_deleted_event .. fragments.locked_event .. fragments.unlocked_event .. fragments.marked_as_duplicate_event .. fragments.unmarked_as_duplicate_event

  if config.values.default_to_projects_v2 then
    M.pull_request = M.pull_request
      .. fragments.added_to_project_v2_event
      .. fragments.removed_from_project_v2_event
      .. fragments.project_v2_item_status_changed_event
  end

  ---@class octo.IssueTimelineItemConnection : octo.fragments.IssueTimelineItemsConnection
  --- @field pageInfo octo.PageInfo
  --- @field filteredCount integer

  ---@class octo.Issue : octo.fragments.IssueInformation, octo.ReactionGroupsFragment
  ---@field _loadState? "shell"|"complete"
  ---@field participants { nodes: { login: string }[] }
  ---@field parent octo.fragments.Issue
  ---@field projectItems? octo.fragments.ProjectsV2Connection
  ---@field timelineItems octo.IssueTimelineItemConnection
  ---@field _timelineIncomplete? boolean
  ---@field labels octo.fragments.LabelConnection
  ---@field assignees octo.fragments.AssigneeConnection
  ---@field viewerCanSubscribe boolean
  ---@field viewerSubscription octo.SubscriptionState

  -- https://docs.github.com/en/free-pro-team@latest/graphql/reference/objects#issue
  M.issue = [[
query($endCursor: String, $owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    issue(number: $number) {
      ...IssueInformationFragment
      participants(first:10) {
        nodes {
          login
        }
      }
      parent {
        ...IssueFields
      }
      ...ReactionGroupsFragment
      %s
      timelineItems(first: 100, after: $endCursor) {
        totalCount
        filteredCount
        pageInfo {
          hasNextPage
          endCursor
        }
        ...IssueTimelineItemsConnectionFragment
      }
      labels(first: 20) {
        ...LabelConnectionFragment
      }
      assignees(first: 20) {
        ...AssigneeConnectionFragment
      }
      blockedBy(first: 10) {
        nodes { ...IssueFields }
      }
      blocking(first: 10) {
        nodes { ...IssueFields }
      }
      viewerCanSubscribe
      viewerSubscription
    }
  }
}
]] .. fragments.cross_referenced_event .. fragments.issue .. fragments.pull_request .. fragments.connected_event .. fragments.milestoned_event .. fragments.demilestoned_event .. fragments.reaction_groups .. fragments.label .. fragments.label_connection .. fragments.assignee_connection .. fragments.issue_comment .. fragments.assigned_event .. fragments.unassigned_event .. fragments.labeled_event .. fragments.unlabeled_event .. fragments.closed_event .. fragments.reopened_event .. fragments.renamed_title_event .. fragments.issue_timeline_items_connection .. fragments.issue_information .. fragments.referenced_event .. fragments.pinned_event .. fragments.unpinned_event .. fragments.subissue_added_event .. fragments.subissue_removed_event .. fragments.parent_issue_added_event .. fragments.parent_issue_removed_event .. fragments.issue_type_added_event .. fragments.issue_type_removed_event .. fragments.issue_type_changed_event .. fragments.comment_deleted_event .. fragments.blocked_by_added_event .. fragments.blocked_by_removed_event .. fragments.blocking_added_event .. fragments.blocking_removed_event .. fragments.transferred_event .. fragments.locked_event .. fragments.unlocked_event .. fragments.marked_as_duplicate_event .. fragments.unmarked_as_duplicate_event

  if config.values.default_to_projects_v2 then
    M.issue = M.issue
      .. fragments.added_to_project_v2_event
      .. fragments.removed_from_project_v2_event
      .. fragments.project_v2_item_status_changed_event
  end

  local pull_fragments_start = M.pull_request:find("fragment CrossReferencedEventFragment", 1, true)
  local issue_fragments_start = M.issue:find("fragment CrossReferencedEventFragment", 1, true)
  local pull_fragment_definitions = M.pull_request:sub(pull_fragments_start)
  local issue_fragment_definitions = M.issue:sub(issue_fragments_start)
  local function replace_first(value, source, replacement)
    local start = value:find(source, 1, true)
    if not start then
      return value
    end
    return value:sub(1, start - 1) .. replacement .. value:sub(start + #source)
  end
  local function remove_fragment(definitions, fragment)
    local start = definitions:find(fragment, 1, true)
    if start then
      return definitions:sub(1, start - 1) .. definitions:sub(start + #fragment)
    end
    return definitions
  end
  local function remove_field(query, field)
    local start = assert(query:find(field, 1, true), "query field missing: " .. field)
    local open = assert(query:find("{", start, true), "query field has no selection: " .. field)
    local depth = 0
    for index = open, #query do
      local char = query:sub(index, index)
      if char == "{" then
        depth = depth + 1
      elseif char == "}" then
        depth = depth - 1
        if depth == 0 then
          local finish = index
          if query:sub(finish + 1, finish + 1) == "\n" then
            finish = finish + 1
          end
          return query:sub(1, start - 1) .. query:sub(finish + 1)
        end
      end
    end
    error("unterminated query field: " .. field)
  end
  local pull_review_fast = [[
fragment PullRequestReviewFastFragment on PullRequestReview {
  id
  databaseId
  body
  createdAt
  viewerCanUpdate
  viewerCanDelete
  ...ReactionGroupsFragment
  author { login }
  viewerDidAuthor
  state
  comments(last: 100) {
    totalCount
    nodes { id }
  }
}
]]
  local pull_timeline_fast = replace_first(
    replace_first(
      fragments.pull_request_timeline_items_connection,
      "fragment PullRequestTimelineItemsConnectionFragment",
      "fragment PullRequestTimelineItemsFastConnectionFragment"
    ),
    "...PullRequestReviewFragment",
    "...PullRequestReviewFastFragment"
  )
  local pull_fast_fragment_definitions = replace_first(
    replace_first(pull_fragment_definitions, fragments.pull_request_timeline_items_connection, pull_timeline_fast),
    fragments.pull_request_review,
    pull_review_fast
  )
  local pull_shell_fragment_definitions = remove_fragment(
    remove_fragment(pull_fast_fragment_definitions, fragments.review_thread_information),
    fragments.review_thread_comment
  )
  local pull_page_fragment_definitions = remove_fragment(
    remove_fragment(
      remove_fragment(
        remove_fragment(pull_fast_fragment_definitions, fragments.review_thread_information),
        fragments.review_thread_comment
      ),
      fragments.label_connection
    ),
    fragments.assignee_connection
  )
  local pull_request_body = M.pull_request:sub(1, pull_fragments_start - 1)
  local pull_request_fast_body = remove_field(
    remove_field(
      remove_field(pull_request_body, "rulesets(first: 10, includeParents: true)"),
      "reviewThreads(last:100)"
    ),
    "latestOpinionatedReviews(first: 100)"
  )
  pull_request_fast_body = remove_field(pull_request_fast_body, "statusCheckRollup {")

  M.pull_request_fast_full = replace_first(
    pull_request_fast_body,
    "...PullRequestTimelineItemsConnectionFragment",
    "...PullRequestTimelineItemsFastConnectionFragment"
  ) .. pull_shell_fragment_definitions

  M.pull_request_fast = [[
query($owner: String!, $name: String!, $number: Int!, $timelineCount: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      id
      isDraft
      number
      state
      title
      body
      createdAt
      lastEditedAt
      includesCreatedEdit
      closedAt
      updatedAt
      url
      headRepository { nameWithOwner }
      closingIssuesReferences(first: 10) {
        totalCount
        nodes { ...IssueFields }
      }
      merged
      mergedBy {
        ... on Organization { name }
        ... on Bot { login }
        ... on User { login isViewer }
        ... on Mannequin { login }
      }
      additions
      deletions
      commits(first: 1) { totalCount }
      participants(first: 10) { nodes { login } }
      changedFiles
      headRefName
      headRefOid
      baseRefName
      baseRefOid
      baseRepository { name nameWithOwner }
      milestone {
        title
        state
        openIssueCount
        closedIssueCount
        progressPercentage
      }
      author { login }
      authorAssociation
      viewerDidAuthor
      viewerCanUpdate
      viewerCanSubscribe
      viewerSubscription
      ...ReactionGroupsFragment
      %s
      timelineItems(last: $timelineCount) {
        totalCount
        filteredCount
        ...PullRequestTimelineItemsFastConnectionFragment
      }
      reviewDecision
      labels(first: 20) { ...LabelConnectionFragment }
      assignees(first: 20) { ...AssigneeConnectionFragment }
      reviewRequests(first: 20) {
        totalCount
        nodes {
          asCodeOwner
          requestedReviewer {
            ... on User { login isViewer }
            ... on Mannequin { login }
            ... on Bot { login }
            ... on Team { name }
          }
        }
      }
      mergeStateStatus
      mergeable
      autoMergeRequest { enabledBy { login } mergeMethod }
      isMergeQueueEnabled
      mergeQueueEntry {
        position
        state
        enqueuedAt
        estimatedTimeToMerge
        enqueuer { login }
      }
    }
  }
}
]] .. pull_shell_fragment_definitions

  M.pull_request_checks = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      baseRefOid
      headRefOid
      statusCheckRollup {
        state
        contexts(first: 100) {
          nodes {
            ... on CheckRun {
              __typename
              name
              conclusion
              status
              isRequired(pullRequestNumber: $number)
            }
            ... on StatusContext {
              __typename
              context
              state
              isRequired(pullRequestNumber: $number)
            }
          }
        }
      }
    }
  }
}
]]

  M.pull_request_review_metadata = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      baseRefOid
      headRefOid
      changedFiles
      files(first: 100) {
        nodes {
          path
          viewerViewedState
        }
      }
    }
  }
}
]]

  M.pull_request_review_threads = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      reviewThreads(last: 100) {
        nodes {
          ...ReviewThreadInformationFragment
          comments(first: 100) {
            nodes { ...ReviewThreadCommentFragment }
          }
        }
      }
    }
  }
}
]] .. fragments.reaction_groups .. fragments.review_thread_information .. fragments.review_thread_comment

  M.pull_request_rulesets = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    rulesets(first: 10, includeParents: true) {
      nodes {
        name
        enforcement
        target
        conditions {
          refName {
            include
            exclude
          }
        }
        rules(first: 25) {
          nodes {
            type
            parameters {
              ... on PullRequestParameters {
                requiredApprovingReviewCount
                dismissStaleReviewsOnPush
                requireCodeOwnerReview
                requireLastPushApproval
                requiredReviewThreadResolution
              }
              ... on RequiredStatusChecksParameters {
                requiredStatusChecks {
                  context
                }
                strictRequiredStatusChecksPolicy
              }
            }
          }
        }
      }
    }
    pullRequest(number: $number) {
      latestOpinionatedReviews(first: 100) {
        nodes {
          state
        }
      }
    }
  }
}
]]

  M.issue_fast = [[
query($owner: String!, $name: String!, $number: Int!, $timelineCount: Int!) {
  repository(owner: $owner, name: $name) {
    issue(number: $number) {
      ...IssueInformationFragment
      participants(first: 10) { nodes { login } }
      parent { ...IssueFields }
      ...ReactionGroupsFragment
      %s
      timelineItems(last: $timelineCount) {
        totalCount
        filteredCount
        ...IssueTimelineItemsConnectionFragment
      }
      labels(first: 20) { ...LabelConnectionFragment }
      assignees(first: 20) { ...AssigneeConnectionFragment }
      blockedBy(first: 10) { nodes { ...IssueFields } }
      blocking(first: 10) { nodes { ...IssueFields } }
      viewerCanSubscribe
      viewerSubscription
    }
  }
}
]] .. issue_fragment_definitions

  -- GitHub underreports filteredCount on skip queries unless totalCount is selected as well.
  M.pull_request_timeline_page = [[
query($owner: String!, $name: String!, $number: Int!, $skip: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      timelineItems(first: 100, skip: $skip) {
        totalCount
        filteredCount
        ...PullRequestTimelineItemsFastConnectionFragment
      }
    }
  }
}
]] .. pull_page_fragment_definitions

  local issue_page_fragment_definitions = remove_fragment(
    remove_fragment(
      remove_fragment(issue_fragment_definitions, fragments.issue_information),
      fragments.label_connection
    ),
    fragments.assignee_connection
  )

  M.issue_timeline_page = [[
query($owner: String!, $name: String!, $number: Int!, $skip: Int!) {
  repository(owner: $owner, name: $name) {
    issue(number: $number) {
      timelineItems(first: 100, skip: $skip) {
        totalCount
        filteredCount
        ...IssueTimelineItemsConnectionFragment
      }
    }
  }
}
]] .. issue_page_fragment_definitions

  M.discussion_fast = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    discussion(number: $number) {
      ...DiscussionDetailsFragment
      labels(first: 20) { ...LabelConnectionFragment }
      comments(last: 10) {
        totalCount
        nodes {
          ...DiscussionCommentFragment
          replies(first: 15) {
            totalCount
            nodes { ...DiscussionCommentFragment }
          }
        }
      }
    }
  }
}
]] .. fragments.reaction_groups .. fragments.label_connection .. fragments.label .. fragments.discussion_info .. fragments.discussion_details .. fragments.discussion_poll .. fragments.discussion_poll_option .. fragments.discussion_comment

  ---@class octo.queries.IssueKind
  ---@field data {
  ---  repository: {
  ---    issueOrPullRequest: {
  ---      __typename: "Issue"|"PullRequest"?,
  ---    },
  ---    discussion: {
  ---      __typename: "Discussion",
  ---    },
  ---  },
  ---}

  -- https://docs.github.com/en/graphql/reference/unions#issueorpullrequest
  M.issue_kind = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    issueOrPullRequest(number: $number) {
      __typename
    }
    discussion(number: $number) {
      __typename
    }
  }
}
]]

  ---@class octo.DiscussionSummary : octo.fragments.DiscussionInfo
  ---@field createdAt string
  ---@field body string
  ---@field labels octo.fragments.LabelConnection

  M.discussion_summary = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    discussion(number: $number) {
      ...DiscussionInfoFragment
      createdAt
      body
      labels(first: 20) {
        ...LabelConnectionFragment
      }
    }
  }
}
]] .. fragments.discussion_info .. fragments.label_connection .. fragments.label
  ---@class octo.PullRequestSummary
  ---@field __typename "PullRequest"
  ---@field headRefName string
  ---@field baseRefName string
  ---@field createdAt string
  ---@field state string
  ---@field isDraft boolean
  ---@field number integer
  ---@field title string
  ---@field body string
  ---@field repository { nameWithOwner: string }
  ---@field author { login: string }
  ---@field authorAssociation string
  ---@field labels octo.fragments.LabelConnection

  ---@class octo.IssueSummary
  ---@field __typename "Issue"
  ---@field createdAt string
  ---@field state string
  ---@field stateReason string
  ---@field number integer
  ---@field title string
  ---@field body string
  ---@field repository { nameWithOwner: string }
  ---@field author { login: string }
  ---@field authorAssociation string
  ---@field labels octo.fragments.LabelConnection

  ---@alias octo.IssueOrPullRequestSummary octo.PullRequestSummary|octo.IssueSummary

  -- https://docs.github.com/en/graphql/reference/unions#issueorpullrequest
  M.issue_summary = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    issueOrPullRequest(number: $number) {
      ... on PullRequest {
        __typename
        headRefName
        baseRefName
        createdAt
        state
        isDraft
        number
        title
        body
        repository { nameWithOwner }
        author { login }
        authorAssociation
        labels(first: 20) {
          ...LabelConnectionFragment
        }
      }
      ... on Issue {
        __typename
        createdAt
        state
        stateReason
        number
        title
        body
        repository { nameWithOwner }
        author { login }
        authorAssociation
        labels(first: 20) {
          ...LabelConnectionFragment
        }
      }
    }
  }
}
]] .. fragments.label_connection .. fragments.label

  -- https://docs.github.com/en/free-pro-team@latest/graphql/reference/objects#repository
  M.repository_id = [[
query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) {
    id
  }
}
]]

  ---@class octo.queries.RepositoryTemplates.data.repository
  ---@field issueTemplates { body: string, about: string, name: string, title: string }[]
  ---@field pullRequestTemplates { body: string, filename: string }[]

  -- https://docs.github.com/en/free-pro-team@latest/graphql/reference/objects#repository
  -- https://docs.github.com/en/graphql/reference/objects#issuetemplate
  -- https://docs.github.com/en/graphql/reference/objects#pullrequesttemplate
  M.repository_templates = [[
query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) {
    issueTemplates { body about name title  }
    pullRequestTemplates { body filename }
  }
}
]]

  ---https://docs.github.com/en/graphql/reference/input-objects#issuefilters
  ---@class octo.queries.IssueFilters
  ---@field assignee? string
  ---@field createdBy? string
  ---@field labels? string[]
  ---@field mentioned? string
  ---@field milestone string
  ---@field milestoneNumber? string
  ---@field since? string
  ---@field states? string[]
  ---@field type? string
  ---@field viewerSubscribed? boolean

  --- https://docs.github.com/en/graphql/reference/input-objects#issueorder
  ---@class octo.queries.IssueOrder
  ---@field direction string
  ---@field field string

  -- https://docs.github.com/en/free-pro-team@latest/graphql/reference/objects#issue
  -- https://docs.github.com/en/free-pro-team@latest/graphql/reference/input-objects#issueorder
  -- https://docs.github.com/en/free-pro-team@latest/graphql/reference/input-objects#issuefilters
  -- filter eg: labels: ["help wanted", "bug"]
  M.issues = [[
query(
  $owner: String!,
  $name: String!,
  $endCursor: String,
  $filter_by: IssueFilters,
  $order_by: IssueOrder,
) {
  repository(owner: $owner, name: $name) {
    issues(first: 100, after: $endCursor, filterBy: $filter_by, orderBy: $order_by) {
      nodes {
        __typename
        id
        number
        title
        url
        repository { nameWithOwner }
        state
        stateReason
      }
      pageInfo {
        hasNextPage
        endCursor
      }
    }
  }
}
]]

  ---

  M.pull_requests = [[
query(
  $owner: String!,
  $name: String!,
  $base_ref_name: String,
  $head_ref_name: String,
  $labels: [String!],
  $states: [PullRequestState!],
  $order_by: IssueOrder,
  $endCursor: String,
) {
  repository(owner: $owner, name: $name) {
    pullRequests(
      first: 100,
      after: $endCursor,
      baseRefName: $base_ref_name,
      headRefName: $head_ref_name,
      labels: $labels,
      states: $states,
      orderBy: $order_by,
    ) {
      nodes {
        __typename
        number
        title
        url
        repository { nameWithOwner }
        headRefName
        isDraft
        state
      }
      pageInfo {
        hasNextPage
        endCursor
      }
    }
  }
}
]]

  M.search_count = [[
query($prompt: String!, $type: SearchType = ISSUE) {
  search(query: $prompt, type: $type, last: 100) {
    issueCount
  }
}
]]

  M.search = [[
query($prompt: String!, $type: SearchType = ISSUE, $last: Int = 100) {
  search(query: $prompt, type: $type, last: $last) {
    nodes {
      ... on Issue {
        __typename
        number
        url
        title
        state
        repository { nameWithOwner }
        stateReason
      }
      ... on PullRequest {
        __typename
        number
        title
        url
        state
        isDraft
        repository { nameWithOwner }
      }
      ... on Discussion {
        __typename
        category {
          name
        }
        ...DiscussionInfoFragment
      }
      ... on Repository {
        __typename
        ...RepositoryFragment
      }
      ... on Organization {
        __typename
        login
        name
        url
      }
      ... on User {
        __typename
        login
      }
    }
  }
}
]] .. fragments.discussion_info .. fragments.repository

  M.discussions = [[
query(
  $owner: String!,
  $name: String!,
  $states: [DiscussionState!],
  $orderBy: DiscussionOrderField!,
  $direction: OrderDirection!,
  $endCursor: String
) {
  repository(owner: $owner, name: $name) {
    discussions(first: 100, after: $endCursor, states: $states, orderBy: {field: $orderBy, direction: $direction}) {
      nodes {
        __typename
        ...DiscussionInfoFragment
        answer {
          author {
            login
          }
          body
        }
      }
      pageInfo {
        hasNextPage
        endCursor
      }
    }
  }
}
]] .. fragments.discussion_info

  M.discussion_categories = [[
query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) {
    discussionCategories(first: 20) {
      nodes {
        id
        name
        emoji
      }
    }
  }
}
]]
  ---@class octo.DiscussionComment : octo.fragments.DiscussionComment
  ---@field replies {
  ---  totalCount: integer,
  ---  nodes: octo.fragments.DiscussionComment[],
  ---  pageInfo: octo.PageInfo,
  ---}

  ---@class octo.Discussion : octo.fragments.DiscussionDetails
  ---@field _loadState? "shell"|"complete"
  ---@field _timelineIncomplete? boolean
  ---@field labels octo.fragments.LabelConnection
  ---@field comments {
  ---  totalCount: integer,
  ---  nodes: octo.DiscussionComment[],
  ---}

  ---@class octo.PreviewObject
  ---@field id string
  ---@field number integer
  ---@field title string
  ---@field body string
  ---@field _loadState? "shell"|"complete"
  ---@field _timelineIncomplete? boolean
  ---@field timelineItems? { filteredCount: integer, nodes: table[] }
  ---@field comments? { totalCount: integer, nodes: octo.DiscussionComment[] }
  ---@field statusCheckRollup? { state: string, contexts?: { nodes: table[] } }|vim.NIL

  ---@class octo.LoadShell : octo.PreviewObject
  ---@field _loadState "shell"

  ---@class octo.CompletePreviewObject : octo.PreviewObject
  ---@field _loadState "complete"

  ---@class octo.CachedPullDiff
  ---@field number integer
  ---@field title string
  ---@field diff string
  ---@field diffFingerprint? string

  ---@class octo.PersistentObjectCacheEntry
  ---@field object octo.PullRequest|octo.Issue|octo.Discussion|octo.CachedPullDiff

  M.discussion = [[
query($owner: String!, $name: String!, $number: Int!, $endCursor: String) {
  repository(owner: $owner, name: $name) {
    discussion(number: $number) {
      ...DiscussionDetailsFragment
      labels(first: 20) {
        ...LabelConnectionFragment
      }
      comments(first: 25, after: $endCursor) {
        totalCount
        nodes {
          ...DiscussionCommentFragment
          replies(first: 15) {
            totalCount
            nodes {
              ...DiscussionCommentFragment
            }
          }
        }
        pageInfo {
          hasNextPage
          endCursor
        }
      }
    }
  }
}
]] .. fragments.reaction_groups .. fragments.label_connection .. fragments.label .. fragments.discussion_info .. fragments.discussion_details .. fragments.discussion_poll .. fragments.discussion_poll_option .. fragments.discussion_comment

  M.discussion_full_recent = [[
query($owner: String!, $name: String!, $number: Int!, $beforeCursor: String) {
  repository(owner: $owner, name: $name) {
    discussion(number: $number) {
      ...DiscussionDetailsFragment
      labels(first: 20) { ...LabelConnectionFragment }
      comments(last: 100, before: $beforeCursor) {
        totalCount
        nodes {
          ...DiscussionCommentFragment
          replies(first: 15) {
            totalCount
            nodes { ...DiscussionCommentFragment }
          }
        }
        pageInfo {
          hasPreviousPage
          startCursor
        }
      }
    }
  }
}
]] .. fragments.reaction_groups .. fragments.label_connection .. fragments.label .. fragments.discussion_info .. fragments.discussion_details .. fragments.discussion_poll .. fragments.discussion_poll_option .. fragments.discussion_comment

  ---@class octo.Release : octo.ReactionGroupsFragment
  --- @field id string
  --- @field name string
  --- @field tagName string
  --- @field tagCommit { abbreviatedOid: string }
  --- @field url string
  --- @field isPrerelease boolean
  --- @field isLatest boolean
  --- @field publishedAt string
  --- @field description string
  --- @field author { login: string }
  --- @field releaseAssets {
  ---   nodes: {
  ---     name: string,
  ---     downloadUrl: string,
  ---     downloadCount: number,
  ---     size: number,
  ---     updatedAt: string,
  ---   }[] }

  M.release = [[
query($owner: String!, $name: String!, $tag: String!) {
  repository(owner: $owner, name: $name) {
    release(tagName: $tag) {
      id
      name
      tagName
      tagCommit {
        abbreviatedOid
      }
      url
      isPrerelease
      isLatest
      publishedAt
      description
      releaseAssets(first: 100) {
        nodes {
          name
          downloadUrl
          downloadCount
          size
          updatedAt
        }
      }
      author {
        login
      }
      ...ReactionGroupsFragment
    }
  }
}
]] .. fragments.reaction_groups

  -- https://docs.github.com/en/graphql/reference/objects#projectv2
  M.projects_v2 = [[
query($owner: String!, $name: String!, $viewer: String!) {
  repository(owner: $owner, name: $name) {
    projects: projectsV2(first: 100) {
      nodes {
        id
        title
        url
        closed
        number
        owner {
          ... on User {
            login
          }
          ... on Organization {
            login
          }
        }
        columns: field(name: "Status") {
          ... on ProjectV2SingleSelectField {
            id
            options {
              id
              name
            }
          }
        }
      }
    }
  }
  user(login: $viewer) {
    projects: projectsV2(first: 100) {
      nodes {
        id
        title
        url
        closed
        number
        owner {
          ... on User {
            login
          }
          ... on Organization {
            login
          }
        }
        columns: field(name: "Status") {
          ... on ProjectV2SingleSelectField {
            id
            options {
              id
              name
            }
          }
        }
      }
    }
  }
  organization(login: $owner) {
    projects: projectsV2(first: 100) {
      nodes {
        id
        title
        url
        closed
        number
        owner {
          ... on User {
            login
          }
          ... on Organization {
            login
          }
        }
        columns: field(name: "Status") {
          ... on ProjectV2SingleSelectField {
            id
            options {
              id
              name
            }
          }
        }
      }
    }
  }
}
]]

  -- https://docs.github.com/en/graphql/reference/objects#label
  M.labels = [[
query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) {
    labels(first: 100) {
      ...LabelConnectionFragment
    }
  }
}
]] .. fragments.label_connection .. fragments.label

  M.issue_labels = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    issue(number: $number) {
      labels(first: 100) {
        ...LabelConnectionFragment
      }
    }
  }
}
]] .. fragments.label_connection .. fragments.label

  M.discussion_labels = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    discussion(number: $number) {
      labels(first: 100) {
        ...LabelConnectionFragment
      }
    }
  }
}
]] .. fragments.label_connection .. fragments.label

  M.pull_request_labels = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      labels(first: 100) {
        ...LabelConnectionFragment
      }
    }
  }
}
]] .. fragments.label_connection .. fragments.label

  M.pull_request_reviewers = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      reviewRequests(first: 100) {
        totalCount
        nodes {
          requestedReviewer {
            ... on User {
              id
              login
              name
            }
            ... on Mannequin {
              id
              login
            }
            ... on Bot {
              login
            }
            ... on Team {
              id
              name
            }
          }
        }
      }
    }
  }
}
]]

  M.issue_assignees = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    issue(number: $number) {
      assignees(first: 100) {
        ...AssigneeConnectionFragment
      }
    }
  }
}
]] .. fragments.assignee_connection

  M.pull_request_assignees = [[
query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      assignees(first: 100) {
        ...AssigneeConnectionFragment
      }
    }
  }
}
]] .. fragments.assignee_connection
  ---@class octo.UserProfile
  ---@field login string
  ---@field bio string
  ---@field company string
  ---@field followers { totalCount: integer }
  ---@field following { totalCount: integer }
  ---@field hovercard { contexts: { message: string }[] }
  ---@field hasSponsorsListing boolean
  ---@field isEmployee boolean
  ---@field isViewer boolean
  ---@field location string
  ---@field organizations { nodes: { name: string }[] }
  ---@field name string
  ---@field status { emoji: string, message: string }
  ---@field twitterUsername string
  ---@field websiteUrl string

  ---@class octo.queries.UserProfile
  ---@field data {
  ---  user: octo.UserProfile,
  ---}

  M.user_profile = [[
query($login: String!) {
  user(login: $login) {
    login
    bio
    company
    followers(first: 1) {
      totalCount
    }
    following(first: 1) {
      totalCount
    }
    hovercard {
      contexts {
        message
      }
    }
    hasSponsorsListing
    isEmployee
    isViewer
    location
    organizations(last: 5) {
      nodes {
        name
      }
    }
    name
    status {
      emoji
      message
    }
    twitterUsername
    websiteUrl
  }
}
]]

  M.changed_files = [[
query($owner: String!, $name: String!, $number: Int!, $endCursor: String) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      files(first: 100, after: $endCursor) {
        nodes {
          additions
          deletions
          path
        }
        pageInfo {
          hasNextPage
          endCursor
        }
      }
    }
  }
}
]]

  M.file_content = [[
query($owner: String!, $name: String!, $expression: String!) {
  repository(owner: $owner, name: $name) {
    object(expression: $expression) {
      ... on Blob {
        text
      }
    }
  }
}
]]

  M.directory_file_content = [[
query($owner: String!, $name: String!, $expression: String!) {
  repository(owner: $owner, name: $name) {
    object(expression: $expression) {
      ... on Tree {
        entries {
          name
          object {
            ... on Blob {
              text
            }
          }
        }
      }
    }
  }
}
]]

  ---@class octo.queries.ReactionsForObject
  ---@field data {
  ---  node: octo.fragments.ReactionGroupsUsers,
  ---}

  M.reactions_for_object = [[
query($id: ID!) {
  node(id: $id) {
    ... on Issue {
      ...ReactionGroupsUsersFragment
    }
    ... on PullRequest {
      ...ReactionGroupsUsersFragment
    }
    ... on PullRequestReviewComment {
      ...ReactionGroupsUsersFragment
    }
    ... on PullRequestReview {
      ...ReactionGroupsUsersFragment
    }
    ... on IssueComment {
      ...ReactionGroupsUsersFragment
    }
    ... on Discussion {
      ...ReactionGroupsUsersFragment
    }
    ... on DiscussionComment {
      ...ReactionGroupsUsersFragment
    }
  }
}
]] .. fragments.reaction_groups_users

  M.mentionable_users = [[
query($owner: String!, $name: String!, $endCursor: String) {
  repository(owner: $owner, name: $name) {
      mentionableUsers(first: 100, after: $endCursor) {
      pageInfo {
        endCursor
        hasNextPage
      }
      nodes {
        id
        login
        name
      }
    }
  }
}
]]

  M.assignable_users = [[
query($owner: String!, $name: String! $endCursor: String) {
  repository(owner: $owner, name: $name) {
    assignableUsers(first: 100, after: $endCursor) {
      pageInfo {
        endCursor
        hasNextPage
      }
      nodes {
        id
        login
        name
      }
    }
  }
}
]]

  M.users = [[
query($prompt: String!, $endCursor: String) {
  search(query: $prompt, type: USER, first: 100) {
    nodes {
      ... on User {
        id
        login
      }
      ... on Organization {
        id
        login
        teams(first:100, after: $endCursor) {
          totalCount
          nodes {
            id
            name
          }
          pageInfo {
            hasNextPage
            endCursor
          }
        }
      }
    }
  }
}
]]

  M.repos = [[
query($login: String!, $endCursor: String) {
  repositoryOwner(login: $login) {
    repositories(first: 10, after: $endCursor, ownerAffiliations: [COLLABORATOR, ORGANIZATION_MEMBER, OWNER]) {
      nodes {
        ...RepositoryFragment
      }
      pageInfo {
        hasNextPage
        endCursor
      }
    }
  }
}
]] .. fragments.repository
  ---@class octo.Repository : octo.fragments.Repository
  ---@field pushedAt string
  ---@field defaultBranchRef { name: string }
  ---@field securityPolicyUrl string
  ---@field isLocked boolean
  ---@field lockReason string
  ---@field isMirror boolean
  ---@field mirrorUrl string
  ---@field hasProjectsEnabled boolean
  ---@field hasDiscussionsEnabled boolean
  ---@field projectsUrl string
  ---@field homepageUrl string
  ---@field primaryLanguage { name: string, color: string }
  ---@field refs { nodes: { name: string }[] }
  ---@field languages { nodes: { name: string, color: string }[] }
  ---@field viewerHasStarred boolean
  ---@field viewerSubscription octo.SubscriptionState

  M.repository = [[
query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) {
    ...RepositoryFragment
    pushedAt
    defaultBranchRef {
      name
    }
    securityPolicyUrl
    isLocked
    lockReason
    isMirror
    mirrorUrl
    hasProjectsEnabled
    hasDiscussionsEnabled
    projectsUrl
    homepageUrl
    viewerHasStarred
    viewerSubscription
    primaryLanguage {
      name
      color
    }
    refs(last:100, refPrefix: "refs/heads/") {
      nodes {
        name
      }
    }
    languages(first:100) {
      nodes {
        name
        color
      }
    }
  }
}
]] .. fragments.repository

  M.gists = [[
query($privacy: GistPrivacy = ALL, $endCursor: String) {
  viewer {
    gists(first: 100, privacy: $privacy, after: $endCursor) {
      nodes {
        name
        isPublic
        isFork
        description
        createdAt
        files {
          encodedName
          encoding
          extension
          name
          size
          text
        }
      }
      pageInfo {
        hasNextPage
        endCursor
      }
    }
  }
}
]]

  -- https://docs.github.com/en/graphql/reference/queries#user
  M.user = [[
query($login: String!) {
  user(login: $login) {
    id
  }
}
]]

  -- https://docs.github.com/en/graphql/reference/objects#pullrequestreviewthread
  M.repo_labels = [[
query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) {
    labels(first: 100) {
      ...LabelConnectionFragment
    }
  }
}
]] .. fragments.label_connection .. fragments.label

  M.open_milestones = [[
query($name: String!, $owner: String!, $n_milestones: Int!) {
  repository(owner: $owner, name: $name) {
    milestones(first: $n_milestones, states: [OPEN]) {
      nodes {
        id
        title
        description
        url
      }
    }
  }
}
]]

  M.comment_url = [[
query($id: ID!) {
  node(id: $id) {
    ... on IssueComment {
      url
      author {
        login
      }
    }
    ... on PullRequestReviewComment {
      url
      author {
        login
      }
    }
    ... on PullRequestReview {
      url
      author {
        login
      }
    }
    ... on DiscussionComment {
      url
      author {
        login
      }
    }
  }
}
]]

  ---@class octo.IssueType
  ---@field id string
  ---@field name string
  ---@field description string
  ---@field color octo.IssueTypeColor

  M.issue_types = [[
query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) {
    issueTypes(first: 100) {
      nodes {
        id
        name
        description
        color
      }
    }
  }
}
]]

  ---https://docs.github.com/en/communities/setting-up-your-project-for-healthy-contributions/setting-guidelines-for-repository-contributors#about-contributing-guidelines
  M.contributing_file = [[
  query($owner: String!, $name: String!) {
    repository(owner: $owner, name: $name) {
      root: object(expression: "HEAD:CONTRIBUTING.md") {
        ... on Blob {
          text
        }
      }
      docs: object(expression: "HEAD:docs/CONTRIBUTING.md") {
        ... on Blob {
          text
        }
      }
      github: object(expression: "HEAD:.github/CONTRIBUTING.md") {
        ... on Blob {
          text
        }
      }
    }
  }
  ]]

  M.introspective_types = [[
  query {
    __schema {
      types {
        name
        kind
        description
      }
    }
  }
  ]]

  M.introspective_type = [[
  query($name: String!) {
    __type(name: $name) {
      name
      kind
      description
      inputFields {
        name
        description
        type {
          kind
          name
          ofType {
            name
            kind
            ofType {
              name
              kind
            }
          }
        }
      }
      fields(includeDeprecated: true) {
        name
        description
        type {
          name
          kind
          ofType {
            name
            kind
            ofType {
              name
              kind
            }
          }
        }
        args {
          name
          description
          type {
            name
            kind
            ofType {
              name
              kind
              ofType {
                name
                kind
                ofType {
                  name
                  kind
                }
              }
            }
          }
        }
        isDeprecated
        deprecationReason
      }
      interfaces {
        name
      }
      possibleTypes {
        name
      }
      enumValues(includeDeprecated: true) {
        name
        description
        isDeprecated
        deprecationReason
      }
    }
  }
  ]]
  M.updated_at = [[
  query($owner: String!, $name: String!, $number: Int!) {
    rateLimit { limit remaining resetAt }
    repository(owner: $owner, name: $name) {
      issueOrPullRequest(number: $number) {
        ... on Issue { updatedAt }
        ... on PullRequest {
          updatedAt
          baseRefOid
          headRefOid
          mergeStateStatus
          mergeQueueEntry { position state }
          commits(last: 1) {
            nodes {
              commit {
                statusCheckRollup {
                  state
                  contexts(first: 100) {
                    nodes {
                      ... on CheckRun { status conclusion }
                      ... on StatusContext { state }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
  ]]

  M.pull_diff_fingerprint = [[
  query($owner: String!, $name: String!, $number: Int!) {
    rateLimit { limit remaining resetAt }
    repository(owner: $owner, name: $name) {
      pullRequest(number: $number) {
        title
        updatedAt
        baseRefOid
        headRefOid
      }
    }
  }
  ]]

  ---@class octo.UserContentEdit
  ---@field id string
  ---@field editedAt string
  ---@field editor { login: string }
  ---@field diff string

  M.comment_edits = [[
query($id: ID!) {
  node(id: $id) {
    ... on IssueComment {
      userContentEdits(last: 20) {
        totalCount
        nodes {
          id
          editedAt
          editor { login }
          diff
        }
      }
    }
    ... on PullRequestReviewComment {
      userContentEdits(last: 20) {
        totalCount
        nodes {
          id
          editedAt
          editor { login }
          diff
        }
      }
    }
    ... on PullRequestReview {
      userContentEdits(last: 20) {
        totalCount
        nodes {
          id
          editedAt
          editor { login }
          diff
        }
      }
    }
    ... on DiscussionComment {
      userContentEdits(last: 20) {
        totalCount
        nodes {
          id
          editedAt
          editor { login }
          diff
        }
      }
    }
    ... on Issue {
      userContentEdits(last: 20) {
        totalCount
        nodes {
          id
          editedAt
          editor { login }
          diff
        }
      }
    }
    ... on PullRequest {
      userContentEdits(last: 20) {
        totalCount
        nodes {
          id
          editedAt
          editor { login }
          diff
        }
      }
    }
    ... on Discussion {
      userContentEdits(last: 20) {
        totalCount
        nodes {
          id
          editedAt
          editor { login }
          diff
        }
      }
    }
  }
}
]]
  M.is_setup = true
end

return M
