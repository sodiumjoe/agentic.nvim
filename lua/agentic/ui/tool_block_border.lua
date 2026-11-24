local Config = require("agentic.config")
local Theme = require("agentic.theme")
local ToolCallBlocks = require("agentic.ui.tool_call_blocks")

local GLYPHS = {
    TOP_LEFT = "╭",
    BOTTOM_LEFT = "╰",
    HORIZONTAL = "─",
    VERTICAL = "│",
}

local BLANK = " "

local STATUSCOLUMN_EXPR =
    "%!v:lua.require'agentic.ui.tool_block_border'.statuscolumn()"

--- @class agentic.ui.ToolBlockBorder
local ToolBlockBorder = {
    STATUSCOLUMN_EXPR = STATUSCOLUMN_EXPR,
}

--- @return integer|nil bufnr
local function statuscolumn_bufnr()
    local winid = vim.g.statusline_winid
    if type(winid) == "number" and vim.api.nvim_win_is_valid(winid) then
        return vim.api.nvim_win_get_buf(winid)
    end
    local current = vim.api.nvim_get_current_buf()
    if vim.api.nvim_buf_is_valid(current) then
        return current
    end
    return nil
end

--- @param text string
--- @return string text
local function with_highlight(text)
    return "%#" .. Theme.HL_GROUPS.CODE_BLOCK_FENCE .. "#" .. text .. "%*"
end

--- @param bufnr integer
--- @param row integer
--- @param virtnum integer
--- @return string glyph
function ToolBlockBorder.glyph_for_line(bufnr, row, virtnum)
    if virtnum < 0 then
        return BLANK
    end

    local range = ToolCallBlocks.block_range_at_row(bufnr, row)
    if not range then
        return BLANK
    end

    if virtnum > 0 then
        return GLYPHS.VERTICAL
    end

    if row == range.start_row then
        return GLYPHS.TOP_LEFT
    end

    if row == range.end_row then
        return GLYPHS.BOTTOM_LEFT
    end

    return GLYPHS.VERTICAL
end

--- @param winid integer
--- @param lnum integer
--- @param virtnum integer
--- @return string glyph
function ToolBlockBorder.glyph_at(winid, lnum, virtnum)
    if
        virtnum == 0
        and require("agentic.ui.tool_call_fold").group_starts_at(winid, lnum)
    then
        local icon = Config.folding and Config.folding.group_icon
        return type(icon) == "string" and icon ~= "" and icon or BLANK
    end
    return ToolBlockBorder.glyph_for_line(
        vim.api.nvim_win_get_buf(winid),
        lnum - 1,
        virtnum
    )
end

--- @return string text
local function render_statuscolumn()
    local bufnr = statuscolumn_bufnr()
    if not bufnr then
        return BLANK
    end

    local winid = vim.g.statusline_winid
    local glyph = type(winid) == "number"
            and vim.api.nvim_win_is_valid(winid)
            and ToolBlockBorder.glyph_at(winid, vim.v.lnum, vim.v.virtnum)
        or ToolBlockBorder.glyph_for_line(bufnr, vim.v.lnum - 1, vim.v.virtnum)
    if glyph == BLANK then
        return BLANK
    end

    return with_highlight(glyph)
end

--- @return string text
function ToolBlockBorder.statuscolumn()
    local ok, text = pcall(render_statuscolumn)
    if ok then
        return text
    end
    return BLANK
end

return ToolBlockBorder
