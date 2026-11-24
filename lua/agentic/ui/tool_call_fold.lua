local Config = require("agentic.config")
local Theme = require("agentic.theme")

local NS_THINKING = vim.api.nvim_create_namespace("agentic_thinking")
local NS_FOLDED_BLOCKS = vim.api.nvim_create_namespace("agentic_folded_blocks")

--- @alias agentic.ui.ToolCallFold.Kind "tool"|"thought"

--- @type table<integer, table<integer, agentic.ui.ToolCallFold.Kind>>
local block_kinds = {}

--- @class agentic.ui.ToolCallFold
local Fold = {}

--- @class agentic.ui.ToolCallFold.ShouldFoldOpts
--- @field bufnr integer
--- @field start_row integer 0-indexed inclusive
--- @field end_row integer 0-indexed inclusive
--- @field status? agentic.acp.ToolCallStatus
--- @field is_diff boolean

--- @return integer|nil threshold nil when folding is disabled
function Fold.threshold()
    local cfg = Config.folding and Config.folding.tool_calls
    if not cfg or not cfg.enabled then
        return nil
    end
    return math.max(0, cfg.threshold or 0)
end

--- @return boolean enabled
function Fold.thinking_enabled()
    local cfg = Config.folding and Config.folding.thinking
    return cfg ~= nil and cfg.enabled == true
end

--- @return boolean enabled Any chat folding is on
function Fold.enabled()
    return Fold.threshold() ~= nil or Fold.thinking_enabled()
end

--- @return boolean enabled
function Fold.group_adjacent()
    return Config.folding ~= nil and Config.folding.group_adjacent == true
end

--- @return boolean enabled
function Fold.fold_completed_diffs()
    local cfg = Config.folding and Config.folding.tool_calls
    return cfg ~= nil and cfg.fold_completed_diffs == true
end

--- @param status agentic.acp.ToolCallStatus|nil
--- @return boolean should_fold
function Fold.should_auto_fold(status)
    if status == "completed" then
        return true
    end

    if status == "failed" then
        local cfg = Config.folding and Config.folding.tool_calls
        return cfg ~= nil and cfg.fold_on_error == true
    end

    return false
end

--- @param opts agentic.ui.ToolCallFold.ShouldFoldOpts
--- @return boolean should_fold
function Fold.should_fold(opts)
    if
        opts.is_diff
        and not (opts.status == "completed" and Fold.fold_completed_diffs())
    then
        return false
    end

    if not Fold.should_auto_fold(opts.status) then
        return false
    end

    local threshold = Fold.threshold()
    if threshold == nil then
        return false
    end

    if opts.start_row > opts.end_row then
        return false
    end

    local wins = vim.fn.win_findbuf(opts.bufnr)

    if #wins == 0 then
        return false
    end

    local ok, result = pcall(vim.api.nvim_win_text_height, wins[1], {
        start_row = opts.start_row,
        end_row = opts.end_row,
    })

    if not ok or type(result) ~= "table" then
        return false
    end

    return result.all > threshold
end

--- @param bufnr integer
--- @param first integer 1-indexed inclusive
--- @param last integer 1-indexed inclusive
--- @return { kind: agentic.ui.ToolCallFold.Kind, row: integer }[]
local function blocks_within(bufnr, first, last)
    local kinds = block_kinds[bufnr] or {}
    local found = {}
    for _, mark in
        ipairs(
            vim.api.nvim_buf_get_extmarks(
                bufnr,
                NS_FOLDED_BLOCKS,
                { first - 1, 0 },
                { last - 1, -1 },
                {}
            )
        )
    do
        if kinds[mark[1]] then
            found[#found + 1] = { kind = kinds[mark[1]], row = mark[2] }
        end
    end
    return found
end

--- @param winid integer
--- @param lnum integer
--- @return boolean
function Fold.group_starts_at(winid, lnum)
    return vim.api.nvim_win_call(winid, function()
        if vim.fn.foldclosed(lnum) ~= lnum then
            return false
        end
        local bufnr = vim.api.nvim_win_get_buf(winid)
        return #blocks_within(bufnr, lnum, vim.fn.foldclosedend(lnum)) > 1
    end)
end

--- @param count integer
--- @param noun string
--- @return string
local function plural(count, noun)
    return string.format("%d %s%s", count, noun, count == 1 and "" or "s")
end

--- @return string|[string, string][]
function Fold.foldtext()
    local folded = vim.v.foldend - vim.v.foldstart + 1
    local row = vim.v.foldstart - 1
    local blocks = blocks_within(
        vim.api.nvim_get_current_buf(),
        vim.v.foldstart,
        vim.v.foldend
    )
    if #blocks > 1 then
        local tools, thoughts = 0, 0
        for _, block in ipairs(blocks) do
            if block.kind == "tool" then
                tools = tools + 1
            else
                thoughts = thoughts + 1
            end
        end
        local parts = {}
        if tools > 0 then
            parts[#parts + 1] = plural(tools, "tool call")
        end
        if thoughts > 0 then
            parts[#parts + 1] = plural(thoughts, "thought")
        end
        parts[#parts + 1] = plural(folded, "line")
        return "  " .. table.concat(parts, " · ")
    end
    local marks = vim.api.nvim_buf_get_extmarks(
        0,
        NS_THINKING,
        { row, 0 },
        { row, -1 },
        { overlap = true, limit = 1 }
    )
    if marks[1] then
        return {
            {
                string.format(
                    "  Thinking · %d %s",
                    folded,
                    folded == 1 and "line" or "lines"
                ),
                Theme.HL_GROUPS.THINKING,
            },
        }
    end
    return string.format("  %d lines folded - `zo` open | `zc` close", folded)
end

local FOLDTEXT_EXPR = "v:lua.require'agentic.ui.tool_call_fold'.foldtext()"

--- @param winid integer
--- @param _bufnr integer
function Fold.setup_window(winid, _bufnr)
    if not Fold.enabled() then
        return
    end
    if vim.wo[winid].foldmethod ~= "manual" then
        vim.wo[winid][0].foldmethod = "manual"
    end
    if vim.wo[winid].foldlevel ~= 0 then
        vim.wo[winid][0].foldlevel = 0
    end
    vim.wo[winid][0].foldenable = true
    vim.wo[winid][0].foldtext = FOLDTEXT_EXPR
end

--- @param bufnr integer
--- @param lnum integer
--- @return boolean
local function blank(bufnr, lnum)
    local line = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1]
    return line ~= nil and not line:match("%S")
end

--- @param bufnr integer
--- @param lnum integer
--- @return integer|nil first, integer|nil last
local function closed_unit(bufnr, lnum)
    local start = vim.fn.foldclosed(lnum)
    if start == -1 then
        return nil
    end
    local finish = vim.fn.foldclosedend(lnum)
    local blocks = blocks_within(bufnr, start, finish)
    if #blocks > 1 then
        return start, finish
    end
    if
        #blocks == 1
        and blocks[1].row == start - 1
        and vim.fn.foldlevel(start) == 1
    then
        if blocks[1].kind == "tool" then
            return start - 1, finish + 1
        end
        return start, finish
    end
    return nil
end

--- @param bufnr integer
--- @param lnum integer
--- @param step integer
--- @return integer|nil first, integer|nil last
local function neighbour(bufnr, lnum, step)
    local count = vim.api.nvim_buf_line_count(bufnr)
    while lnum >= 1 and lnum <= count and blank(bufnr, lnum) do
        lnum = lnum + step
    end
    if lnum < 1 or lnum > count then
        return nil
    end
    local first, last = closed_unit(bufnr, lnum)
    if first then
        return first, last
    end
    first, last = closed_unit(bufnr, lnum + step)
    if first and (step < 0 and last == lnum or step > 0 and first == lnum) then
        return first, last
    end
    return nil
end

--- @param bufnr integer
--- @param first integer
--- @param last integer
local function delete_group(bufnr, first, last)
    if #blocks_within(bufnr, first, last) < 2 then
        return
    end
    vim.api.nvim_win_set_cursor(0, { first, 0 })
    vim.cmd("silent! noautocmd normal! zd")
end

--- @param bufnr integer
--- @param first integer
--- @param last integer
local function group(bufnr, first, last)
    local before_first, before_last = neighbour(bufnr, first - 1, -1)
    local after_first, after_last = neighbour(bufnr, last + 1, 1)
    if not before_first and not after_first then
        return
    end
    local view = vim.fn.winsaveview()
    if before_first then
        ---@cast before_last integer
        delete_group(bufnr, before_first, before_last)
        first = before_first
    end
    if after_first then
        ---@cast after_last integer
        delete_group(bufnr, after_first, after_last)
        last = after_last
    end
    vim.cmd(string.format("silent! noautocmd %d,%dfold", first, last))
    vim.fn.winrestview(view)
end

--- @param bufnr integer
--- @param start_lnum integer 1-indexed inclusive
--- @param end_lnum integer 1-indexed inclusive
--- @param kind? agentic.ui.ToolCallFold.Kind Records the fold as a block that can join a group
function Fold.close_range(bufnr, start_lnum, end_lnum, kind)
    if not Fold.enabled() then
        return
    end
    if start_lnum > end_lnum then
        return
    end
    local wins = vim.fn.win_findbuf(bufnr)
    if #wins == 0 then
        return
    end
    vim.api.nvim_win_call(wins[1], function()
        vim.cmd(
            string.format("silent! noautocmd %d,%dfold", start_lnum, end_lnum)
        )
        if not kind then
            return
        end
        local id = vim.api.nvim_buf_set_extmark(
            bufnr,
            NS_FOLDED_BLOCKS,
            start_lnum - 1,
            0,
            { right_gravity = false }
        )
        block_kinds[bufnr] = block_kinds[bufnr] or {}
        block_kinds[bufnr][id] = kind
        if Fold.group_adjacent() then
            local first = kind == "tool" and start_lnum - 1 or start_lnum
            local last = kind == "tool" and end_lnum + 1 or end_lnum
            group(bufnr, first, last)
        end
    end)
end

return Fold
