-- plot_results.lua (Create report + dist + step + wait built + POST /screenshot + busy timer)
local state = {
    data = nil,
    projectSigmaMax = {},
    current = "Nx",
    points = {},
    keyIdx = {},
    cursorIdx = 1,
    keyCursor = 1,
    minX = 0, maxX = 1,
    minY = 0, maxY = 1,
    step = 0.05,
    stepInput = "0.05",
    editingStep = false,
    dragging = false,
    tablePage = 1,
    screen = "main",
    reportProject = nil,
    reportStatus = nil,
    constructionReady = false,
    builtProject = nil,
    -- busy timer
    busy = false,
    busyUntil = 0,
    busyText = "",
    lastBusyDraw = 0,
    pendingScreenshot = nil,
}

local MIN_STEP = 0.01
local MAX_TOTAL_POINTS = 4000
local EPS_OVER = 1e-5
local EPS_NEAR = 0.001

local MODEM_SIDE = "back"
local SYNC_PROTOCOL = "sapr_sync"
local SCREENSHOT_URL = "http://127.0.0.1:8080/screenshot"

local function readResult(path)
    if not fs.exists(path) then error("File not found: " .. path) end
    local f = fs.open(path, "r")
    local raw = f.readAll()
    f.close()
    local ok, data = pcall(textutils.unserializeJSON, raw)
    if not ok or not data then error("JSON parse error") end
    return data
end

local function tryLoadProjectSigmaMax(resultPath)
    local map = {}
    local base = resultPath:match("([^/]+)$") or resultPath
    local projName = base:gsub("_result%.json$", ".json")
    if projName == base then projName = base end
    local dir = resultPath:match("^(.*)/[^/]+$") or "."
    local projPath = dir .. "/" .. projName
    if not fs.exists(projPath) then return map end
    local ok, proj = pcall(readResult, projPath)
    if not ok or type(proj) ~= "table" then return map end
    if type(proj.segments) == "table" then
        for _, s in ipairs(proj.segments) do
            if s.id and s.sigma_max then map[s.id] = tonumber(s.sigma_max) end
        end
    end
    if type(proj.model) == "table" and type(proj.model.elements) == "table" then
        for _, e in ipairs(proj.model.elements) do
            local sid = e.segment_id or e.id
            if sid and e.sigma_max and not map[sid] then map[sid] = tonumber(e.sigma_max) end
        end
    end
    return map
end

local function listJsonFiles(dir)
    local files = {}
    if not fs.exists(dir) or not fs.isDir(dir) then return files end
    for _, name in ipairs(fs.list(dir)) do
        if name:match("%.json$") then table.insert(files, dir .. "/" .. name) end
    end
    table.sort(files)
    return files
end

local FILES_PER_PAGE = 20
local FILE_BTN_H = 2

local function pickFile(dir)
    local files = listJsonFiles(dir)
    if #files == 0 then error("No .json files in " .. dir) end
    local page, selected = 1, 1
    local totalPages = math.max(1, math.ceil(#files / FILES_PER_PAGE))
    local Wm, Hm = term.getSize()
    local navBtnW, navBtnH = 14, 2
    local navY = math.min(4 + FILES_PER_PAGE * FILE_BTN_H + 1, Hm - 3)
    local midX = math.floor(Wm / 2) - 5

    local function pageStart() return (page - 1) * FILES_PER_PAGE + 1 end
    local function pageEnd() return math.min(#files, page * FILES_PER_PAGE) end

    local function drawMenu()
        term.setBackgroundColor(colors.black); term.clear()
        term.setCursorPos(2, 1); term.setTextColor(colors.yellow)
        term.write("Select file  Page " .. page .. "/" .. totalPages)

        term.setBackgroundColor(colors.red); term.setTextColor(colors.white)
        term.setCursorPos(Wm - 3, 1); term.write("[X]")
        term.setBackgroundColor(colors.black)

        for i = pageStart(), pageEnd() do
            local row = 4 + (i - pageStart()) * FILE_BTN_H
            if i == selected then term.setBackgroundColor(colors.lime); term.setTextColor(colors.black)
            else term.setBackgroundColor(colors.black); term.setTextColor(colors.white) end
            for r = 0, FILE_BTN_H - 1 do term.setCursorPos(2, row + r); term.write(string.rep(" ", Wm - 4)) end
            term.setCursorPos(4, row + math.floor((FILE_BTN_H - 1) / 2))
            term.write(string.format("%2d. %s", i, files[i]:match("[^/]+$")))
        end

        term.setBackgroundColor(colors.gray); term.setTextColor(colors.white)
        if page > 1 then
            for r = 0, navBtnH - 1 do term.setCursorPos(2, navY + r); term.write(string.rep(" ", navBtnW)) end
            term.setCursorPos(2 + math.floor((navBtnW - 8) / 2), navY); term.write("<< Prev")
        end
        if page < totalPages then
            for r = 0, navBtnH - 1 do term.setCursorPos(Wm - navBtnW - 1, navY + r); term.write(string.rep(" ", navBtnW)) end
            term.setCursorPos(Wm - navBtnW - 1 + math.floor((navBtnW - 8) / 2), navY); term.write("Next >>")
        end
        for r = 0, navBtnH - 1 do term.setCursorPos(midX, navY + r); term.write(string.rep(" ", 11)) end
        term.setCursorPos(midX + 1, navY); term.write("[Refresh]")
        term.setBackgroundColor(colors.black)
    end

    drawMenu()
    while true do
        local event, p1, p2, p3 = os.pullEvent()
        if event == "mouse_click" or event == "monitor_touch" then
            local mx, my = p2, p3
            if my == 1 and mx >= Wm - 3 and mx <= Wm - 1 then
                return nil
            elseif my >= navY and my < navY + navBtnH then
                if page > 1 and mx >= 2 and mx <= 2 + navBtnW then
                    page = page - 1; selected = pageStart(); drawMenu()
                elseif page < totalPages and mx >= Wm - navBtnW - 1 and mx <= Wm - 1 then
                    page = page + 1; selected = pageStart(); drawMenu()
                elseif mx >= midX and mx <= midX + 10 then
                    files = listJsonFiles(dir)
                    totalPages = math.max(1, math.ceil(#files / FILES_PER_PAGE))
                    page = 1; selected = 1
                    drawMenu()
                end
            else
                for i = pageStart(), pageEnd() do
                    local row = 4 + (i - pageStart()) * FILE_BTN_H
                    if my >= row and my < row + FILE_BTN_H then return files[i] end
                end
            end
        end
    end
end

local function segValues(seg, idx)
    if state.current == "Nx" then
        return seg.N_left, seg.N_right
    elseif state.current == "Ux" then
        local d = state.data.displacements
        return d[idx] or 0, d[idx + 1] or 0
    else
        return seg.sigma_left, seg.sigma_right
    end
end

local function uAtXInSegment(seg, i, xLocal)
    local d = state.data
    local L = seg.L
    local uL = d.displacements[i] or 0
    local uR = d.displacements[i + 1] or 0
    local t = xLocal / L
    local u = uL + (uR - uL) * t
    local q = seg.q or 0
    local EA = (seg.E or 1) * (seg.A or 1)
    if EA > 0 then
        u = u + (q / (2 * EA)) * xLocal * (L - xLocal)
    end
    return u
end

local function buildPoints()
    local d = state.data
    local pts = {}
    local x0 = 0
    local totalL = 0
    for _, seg in ipairs(d.internal_forces) do totalL = totalL + seg.L end

    local effStep = state.step
    if effStep < MIN_STEP then effStep = MIN_STEP end
    if totalL > 0 and totalL / effStep > MAX_TOTAL_POINTS then
        effStep = totalL / MAX_TOTAL_POINTS
    end

    for i, seg in ipairs(d.internal_forces) do
        local L = seg.L
        local yL, yR = segValues(seg, i)
        table.insert(pts, {x = x0, y = yL, seg = i, side = "L"})
        if effStep > 0 and L > effStep then
            local n = math.floor(L / effStep)
            for k = 1, n do
                local xl = k * effStep
                if xl < L - 1e-9 then
                    local t = xl / L
                    local y
                    if state.current == "Ux" then
                        y = uAtXInSegment(seg, i, xl)
                    else
                        y = yL + (yR - yL) * t
                    end
                    table.insert(pts, {x = x0 + xl, y = y, seg = i, side = "Mid"})
                end
            end
        end
        table.insert(pts, {x = x0 + L, y = yR, seg = i, side = "R"})
        x0 = x0 + L
    end

    table.sort(pts, function(a, b)
        if math.abs(a.x - b.x) > 1e-9 then return a.x < b.x end
        local order = {R = 1, Mid = 2, L = 3}
        return order[a.side] < order[b.side]
    end)

    state.points = pts
    state.maxX = x0
    state.minX = 0
    if state.maxX <= state.minX then state.maxX = state.minX + 1 end

    local keys = {}
    for idx, p in ipairs(pts) do
        if p.side == "L" or p.side == "R" or idx == 1 or idx == #pts then
            table.insert(keys, idx)
        end
    end
    local uniq = {}
    for _, k in ipairs(keys) do
        if not uniq[#uniq] or uniq[#uniq] ~= k then table.insert(uniq, k) end
    end
    state.keyIdx = uniq

    local minY, maxY = math.huge, -math.huge
    for _, p in ipairs(pts) do
        if p.y < minY then minY = p.y end
        if p.y > maxY then maxY = p.y end
    end
    if minY == math.huge then minY, maxY = 0, 1 end
    if maxY == minY then maxY = minY + 1 end
    state.minY, state.maxY = minY, maxY

    state.cursorIdx = math.min(state.cursorIdx, #state.points)
    if state.cursorIdx < 1 then state.cursorIdx = 1 end
    state.keyCursor = math.min(state.keyCursor, #state.keyIdx)
    if state.keyCursor < 1 then state.keyCursor = 1 end
end

local function selectedInfo()
    local p = state.points[state.cursorIdx]
    if not p then return 0, {0}, {"M"} end
    local vals, sides = {p.y}, {p.side}
    for _, q in ipairs(state.points) do
        if math.abs(q.x - p.x) < 1e-9 and q.side ~= p.side then
            table.insert(vals, q.y); table.insert(sides, q.side)
        end
    end
    local order = {R = 1, Mid = 2, M = 2, L = 3}
    local paired = {}
    for i = 1, #vals do paired[i] = {v = vals[i], s = sides[i]} end
    table.sort(paired, function(a, b) return (order[a.s] or 2) < (order[b.s] or 2) end)
    for i = 1, #paired do vals[i], sides[i] = paired[i].v, paired[i].s end
    return p.x, vals, sides
end

-- ============================================================
-- Мониторы
-- ============================================================
local monGraph = peripheral.wrap("left")
local monTable = peripheral.wrap("monitor_1")
if monGraph then monGraph.setTextScale(0.5) end
if monTable then monTable.setTextScale(0.5) end

local termTarget = monGraph or term.current()
if monGraph then term.redirect(monGraph) end

local W, H = termTarget.getSize()
local TAB_Y, TAB_H = 1, 2
local HEADER_Y = 3
local GRAPH_X = 12
local GRAPH_Y = 6
local GRAPH_W = math.max(1, W - GRAPH_X - 3)
local GRAPH_H = math.max(1, H - GRAPH_Y - 5)
local INFO_Y = H - 1

local TW, TH
if monTable then TW, TH = monTable.getSize() else TW, TH = 80, 52 end

local TABLE_LEFT = 3
local TABLE_BIG_BTN_Y = 2
local TABLE_COL_Y = 4
local TABLE_ROW_START = 6
local TABLE_ROW_MAX = math.max(1, TH - TABLE_ROW_START - 3)

local USABLE_W = math.max(20, TW - TABLE_LEFT - 2)
local COL_W = math.floor((USABLE_W - 3) / 4)
local COL1 = TABLE_LEFT
local COL2 = COL1 + COL_W + 1
local COL3 = COL2 + COL_W + 1
local COL4 = COL3 + COL_W + 1

local REPORT_BTN_W = math.min(USABLE_W, 36)
local REPORT_BTN_X = TW - REPORT_BTN_W - 1

local function toScreen(x, y)
    local xRange = state.maxX - state.minX
    local yRange = state.maxY - state.minY
    if xRange <= 0 then xRange = 1 end
    if yRange <= 0 then yRange = 1 end
    local sx = GRAPH_X + math.floor((x - state.minX) / xRange * GRAPH_W + 0.5)
    local sy = GRAPH_Y + GRAPH_H - math.floor((y - state.minY) / yRange * GRAPH_H + 0.5)
    sx = math.max(GRAPH_X, math.min(GRAPH_X + GRAPH_W, sx))
    sy = math.max(GRAPH_Y, math.min(GRAPH_Y + GRAPH_H, sy))
    return sx, sy
end

local function exactAllAtX(x)
    local d = state.data
    local x0 = 0
    for i, seg in ipairs(d.internal_forces) do
        local L = seg.L
        if x <= x0 + L + 1e-9 then
            local xl = x - x0
            local t = math.max(0, math.min(1, xl / L))
            local nx = seg.N_left + (seg.N_right - seg.N_left) * t
            local sx = seg.sigma_left + (seg.sigma_right - seg.sigma_left) * t
            local ux
            if state.current == "Ux" then
                ux = uAtXInSegment(seg, i, xl)
            else
                local uL = d.displacements[i] or 0
                local uR = d.displacements[i + 1] or 0
                ux = uL + (uR - uL) * t
            end
            return nx, ux, sx, i
        end
        x0 = x0 + L
    end
    local last = d.internal_forces[#d.internal_forces]
    local uLast = d.displacements[#d.internal_forces + 1] or 0
    return last.N_right, uLast, last.sigma_right, #d.internal_forces
end

local function getSigmaMax(seg)
    return tonumber(seg.sigma_max)
        or tonumber(seg.sigma)
        or tonumber(seg.Smax)
        or state.projectSigmaMax[seg.id]
        or nil
end

local function stressStatus(sx, smax)
    if not smax or smax <= 0 then return "ok" end
    local absS = math.abs(sx)
    if absS > smax + EPS_OVER then return "over"
    elseif absS >= smax - EPS_NEAR then return "near"
    else return "ok" end
end

local function buildTableRowsGrouped()
    local d = state.data
    local step = state.step
    if step < MIN_STEP then step = MIN_STEP end

    local rows = {}
    local x0 = 0
    for i, seg in ipairs(d.internal_forces) do
        local L = seg.L
        local smax = getSigmaMax(seg)
        local rodOver, rodNear = false, false

        local xs = {0}
        if L > step then
            local n = math.floor(L / step + 1e-9)
            for k = 1, n do
                local xl = k * step
                if xl < L - 1e-9 then table.insert(xs, xl) end
            end
        end
        if L > 1e-9 then table.insert(xs, L) end

        local subRows = {}
        for _, xl in ipairs(xs) do
            local xv = x0 + xl
            local nx, ux, sx = exactAllAtX(xv)
            local st = stressStatus(sx, smax)
            if st == "over" then rodOver = true
            elseif st == "near" then rodNear = true end
            table.insert(subRows, {kind = "row", x = xv, nx = nx, ux = ux, sx = sx, seg = i, status = st})
        end

        local rodStatus = rodOver and "over" or (rodNear and "near" or "ok")
        table.insert(rows, {kind = "rod", seg = i, L = L, x0 = x0, x1 = x0 + L, smax = smax, status = rodStatus})
        for _, r in ipairs(subRows) do table.insert(rows, r) end
        x0 = x0 + L
    end
    return rows
end

local function findRowIndex(rows, selX)
    local best, bestDist = 1, math.huge
    for i, r in ipairs(rows) do
        if r.kind == "row" then
            local d = math.abs(r.x - selX)
            if d < bestDist then bestDist = d; best = i end
        end
    end
    return best
end

local function writeTableRow(mon, y, vals, bg, fg, col4fg)
    mon.setBackgroundColor(bg or colors.black)
    mon.setCursorPos(1, y)
    mon.write(string.rep(" ", TW))
    local function pad(str, w)
        if #str > w then return str:sub(1, w) end
        return str .. string.rep(" ", w - #str)
    end
    mon.setTextColor(fg or colors.white)
    mon.setCursorPos(COL1, y); mon.write(pad(vals[1], COL_W))
    mon.setCursorPos(COL1 + COL_W, y); mon.write("|")
    mon.setCursorPos(COL2, y); mon.write(pad(vals[2], COL_W))
    mon.setCursorPos(COL2 + COL_W, y); mon.write("|")
    mon.setCursorPos(COL3, y); mon.write(pad(vals[3], COL_W))
    mon.setCursorPos(COL3 + COL_W, y); mon.write("|")
    mon.setTextColor(col4fg or fg or colors.white)
    mon.setCursorPos(COL4, y); mon.write(pad(vals[4], COL_W))
    mon.setBackgroundColor(colors.black)
end

local function drawReportConfirm(mon)
    mon.setBackgroundColor(colors.black)
    mon.clear()
    mon.setCursorPos(2, 2)
    mon.setTextColor(colors.yellow)
    mon.write("Create report")

    mon.setCursorPos(2, 4)
    mon.setTextColor(colors.white)
    mon.write("The current construction will be force-saved.")

    mon.setCursorPos(2, 5)
    mon.write("A different project file will be selected.")

    mon.setCursorPos(2, 7)
    mon.setTextColor(colors.red)
    mon.write("Are you sure you want to continue?")

    mon.setBackgroundColor(colors.red)
    mon.setTextColor(colors.white)
    mon.setCursorPos(4, 10); mon.write("      [ YES ]       ")
    mon.setBackgroundColor(colors.gray)
    mon.setCursorPos(24, 10); mon.write("     [ Cancel ]     ")
    mon.setBackgroundColor(colors.black)
end

local function drawBusy(mon)
    if not mon then return end
    mon.setBackgroundColor(colors.black)
    mon.clear()

    local remain = math.max(0, state.busyUntil - os.clock())

    mon.setCursorPos(2, 2)
    mon.setTextColor(colors.yellow)
    mon.write(state.busyText or "Please wait...")

    mon.setCursorPos(2, 4)
    mon.setTextColor(colors.red)
    mon.write("Do not move / press buttons!")

    mon.setCursorPos(2, 6)
    mon.setTextColor(colors.white)
    mon.write(string.format("Screenshot in %.1f s...", remain))
end

local function drawTable(mon)
    if not mon then return end

    if state.busy then
        drawBusy(mon)
        return
    end

    if state.screen == "confirm_report" then
        drawReportConfirm(mon)
        return
    end

    mon.setBackgroundColor(colors.black)
    mon.clear()

    local rows = buildTableRowsGrouped()
    local overCount, nearCount = 0, 0
    for _, r in ipairs(rows) do
        if r.kind == "row" then
            if r.status == "over" then overCount = overCount + 1
            elseif r.status == "near" then nearCount = nearCount + 1 end
        end
    end

    mon.setCursorPos(TABLE_LEFT, 1)
    mon.setTextColor(colors.yellow)
    mon.write(string.format("Table  X:0..%.2f  Page %d", state.maxX, state.tablePage))
    if overCount > 0 or nearCount > 0 then
        local cx = TABLE_LEFT + 32
        if overCount > 0 then
            mon.setCursorPos(cx, 1); mon.setTextColor(colors.red)
            mon.write(string.format("!>%d", overCount)); cx = cx + 6
        end
        if nearCount > 0 then
            mon.setCursorPos(cx, 1); mon.setTextColor(colors.yellow)
            mon.write(string.format("~%d", nearCount))
        end
    end

    local projName = state.reportProject or "?"
    mon.setCursorPos(REPORT_BTN_X, 1)
    mon.setTextColor(colors.lightGray)
    mon.setBackgroundColor(colors.black)
    mon.write(("Project: " .. tostring(projName)):sub(1, REPORT_BTN_W))

    local btnLabel = "[ Create report ]"
    mon.setBackgroundColor(colors.cyan)
    mon.setTextColor(colors.black)
    for row = 0, 1 do
        mon.setCursorPos(REPORT_BTN_X, TABLE_BIG_BTN_Y + row)
        mon.write(string.rep(" ", REPORT_BTN_W))
    end
    mon.setCursorPos(REPORT_BTN_X + math.floor((REPORT_BTN_W - #btnLabel) / 2), TABLE_BIG_BTN_Y)
    mon.write(btnLabel)
    mon.setBackgroundColor(colors.black)

    local stepBtnW = math.min(USABLE_W, 36)
    local stepBtnLabel = state.editingStep and ("STEP = " .. state.stepInput .. "_") or string.format("STEP = %.3f", state.step)
    mon.setBackgroundColor(state.editingStep and colors.yellow or colors.cyan)
    mon.setTextColor(colors.black)
    for row = 0, 1 do
        mon.setCursorPos(TABLE_LEFT, TABLE_BIG_BTN_Y + row)
        mon.write(string.rep(" ", stepBtnW))
    end
    mon.setCursorPos(TABLE_LEFT + math.floor((stepBtnW - #stepBtnLabel) / 2), TABLE_BIG_BTN_Y)
    mon.write(stepBtnLabel)
    mon.setBackgroundColor(colors.black)

    writeTableRow(mon, TABLE_COL_Y, {"x", "N(x)", "U(x)", "S(x)"}, colors.black, colors.lightGray)
    mon.setCursorPos(TABLE_LEFT, TABLE_COL_Y + 1)
    mon.setTextColor(colors.gray)
    local sep = ""
    for c = 1, USABLE_W do
        local col = TABLE_LEFT + c - 1
        if col == COL1 + COL_W or col == COL2 + COL_W or col == COL3 + COL_W then sep = sep .. "+"
        else sep = sep .. "-" end
    end
    mon.write(sep)

    local selX = state.points[state.cursorIdx] and state.points[state.cursorIdx].x or 0
    local selRow = findRowIndex(rows, selX)
    local totalPages = math.max(1, math.ceil(#rows / TABLE_ROW_MAX))
    if state.tablePage > totalPages then state.tablePage = totalPages end
    if state.tablePage < 1 then state.tablePage = 1 end

    local startRow = (state.tablePage - 1) * TABLE_ROW_MAX + 1
    local endRow = math.min(#rows, startRow + TABLE_ROW_MAX - 1)

    for i = startRow, endRow do
        local r = rows[i]
        local screenRow = TABLE_ROW_START + (i - startRow)
        if r.kind == "rod" then
            mon.setCursorPos(TABLE_LEFT, screenRow)
            mon.setBackgroundColor(colors.black)
            local title = string.format("--- Rod %d  L=%.3f  x=%.3f..%.3f", r.seg, r.L, r.x0, r.x1)
            if r.smax then title = title .. string.format("  Smax=%.3f", r.smax) end
            if r.status == "over" then title = title .. " [OVER] ---"; mon.setTextColor(colors.red)
            elseif r.status == "near" then title = title .. " [NEAR] ---"; mon.setTextColor(colors.yellow)
            else title = title .. " ---"; mon.setTextColor(colors.cyan) end
            mon.write(title .. string.rep(" ", math.max(0, USABLE_W - #title)))
        else
            local fg = colors.white
            if r.status == "over" then fg = colors.red
            elseif r.status == "near" then fg = colors.yellow end
            local marker = (i == selRow) and ">" or " "
            writeTableRow(mon, screenRow, {
                marker .. string.format("%.3f", r.x),
                string.format("%.4f", r.nx),
                string.format("%.4f", r.ux),
                string.format("%.4f", r.sx)
            }, colors.black, fg, fg)
        end
    end

    local navY = TH - 1
    if state.tablePage > 1 then
        mon.setCursorPos(TABLE_LEFT, navY); mon.setBackgroundColor(colors.gray); mon.setTextColor(colors.white)
        mon.write("<< Prev"); mon.setBackgroundColor(colors.black)
    end
    if state.tablePage < totalPages then
        mon.setCursorPos(TW - 10, navY); mon.setBackgroundColor(colors.gray); mon.setTextColor(colors.white)
        mon.write("Next >>"); mon.setBackgroundColor(colors.black)
    end
    local pageStr = string.format("Page %d/%d", state.tablePage, totalPages)
    mon.setCursorPos(TABLE_LEFT + math.floor((USABLE_W - #pageStr) / 2), navY)
    mon.setTextColor(colors.lightGray); mon.write(pageStr)
end

local function chooseXStep(span, width)
    local candidates = {0.5, 1.0, 2.0, 2.5, 5.0, 10.0, 20.0, 50.0, 100.0}
    local minPx = 8
    for _, s in ipairs(candidates) do
        if span / s <= width / minPx then return s end
    end
    return candidates[#candidates]
end

local function chooseYStep(span, height)
    local targetMarks = math.max(3, math.min(6, math.floor(height / 3)))
    local raw = span / targetMarks
    local steps = {0.05, 0.1, 0.2, 0.25, 0.5, 1, 2, 2.5, 5, 10, 20, 50, 100}
    local best = steps[1]
    for _, s in ipairs(steps) do
        if s >= raw then best = s; break end
    end
    return best
end

local function fmtNumShort(v)
    if math.abs(v) < 1e-9 then return "0" end
    if math.abs(v - math.floor(v + 0.5)) < 1e-6 then return string.format("%.0f", v) end
    if math.abs(v * 10 - math.floor(v * 10 + 0.5)) < 1e-6 then return string.format("%.1f", v) end
    return string.format("%.2f", v)
end

local function drawAll()
    term.setBackgroundColor(colors.black); term.clear()

    local tabs = {
        {name = "Nx", x = 2, w = 6, cur = "Nx"},
        {name = "Ux", x = 9, w = 6, cur = "Ux"},
        {name = "Sx", x = 16, w = 6, cur = "Sx"},
        {name = "File", x = 24, w = 8, cur = nil},
    }
    for _, t in ipairs(tabs) do
        local active = (t.cur == state.current)
        term.setBackgroundColor(active and colors.lime or colors.gray)
        term.setTextColor(active and colors.black or colors.white)
        for r = 0, TAB_H - 1 do term.setCursorPos(t.x, TAB_Y + r); term.write(string.rep(" ", t.w)) end
        term.setCursorPos(t.x + math.floor((t.w - #t.name) / 2), TAB_Y + math.floor((TAB_H - 1) / 2))
        term.write(t.name)
    end
    term.setBackgroundColor(colors.black)

    term.setCursorPos(2, HEADER_Y); term.setTextColor(colors.yellow)
    term.write(string.format("Graph: %s  X:0..%.2f  Y:%.2f..%.2f",
        state.current, state.maxX, state.minY, state.maxY))

    term.setTextColor(colors.white); term.setBackgroundColor(colors.black)
    for y = GRAPH_Y, GRAPH_Y + GRAPH_H do
        term.setCursorPos(GRAPH_X, y); term.write("|")
    end
    for x = GRAPH_X, GRAPH_X + GRAPH_W do
        term.setCursorPos(x, GRAPH_Y + GRAPH_H); term.write("-")
    end

    local spanY = state.maxY - state.minY
    if spanY > 0 then
        local stepY = chooseYStep(spanY, GRAPH_H)
        local firstY = math.ceil(state.minY / stepY) * stepY
        for v = firstY, state.maxY + 1e-9, stepY do
            if math.abs(v) > 1e-6 then
                local _, sy = toScreen(state.minX, v)
                if sy >= GRAPH_Y and sy <= GRAPH_Y + GRAPH_H then
                    term.setCursorPos(GRAPH_X - 1, sy); term.setTextColor(colors.lightGray); term.setBackgroundColor(colors.black); term.write("-")
                    local lbl = fmtNumShort(v)
                    term.setCursorPos(math.max(1, GRAPH_X - 2 - #lbl), sy); term.setTextColor(colors.white); term.write(lbl)
                end
            end
        end
    end

    local spanX = state.maxX - state.minX
    if spanX > 0 then
        local stepX = chooseXStep(spanX, GRAPH_W)
        local first = math.ceil(state.minX / stepX) * stepX
        for v = first, state.maxX + 1e-9, stepX do
            local sx, _ = toScreen(v, state.minY)
            if sx >= GRAPH_X and sx <= GRAPH_X + GRAPH_W then
                term.setCursorPos(sx, GRAPH_Y + GRAPH_H); term.setTextColor(colors.lightGray); term.setBackgroundColor(colors.black); term.write("+")
                local lbl = fmtNumShort(v)
                term.setCursorPos(math.max(1, sx - math.floor(#lbl / 2)), GRAPH_Y + GRAPH_H + 1)
                term.setTextColor(colors.lightGray); term.setBackgroundColor(colors.black); term.write(lbl)
            end
        end
    end

    local xTick = 0
    local tickStep = state.step
    if tickStep < MIN_STEP then tickStep = MIN_STEP end
    while xTick <= state.maxX + 1e-9 do
        local sxTick, _ = toScreen(xTick, state.minY)
        if sxTick >= GRAPH_X and sxTick <= GRAPH_X + GRAPH_W then
            term.setCursorPos(sxTick, GRAPH_Y + GRAPH_H - 1); term.setTextColor(colors.gray); term.setBackgroundColor(colors.black); term.write("'")
        end
        xTick = xTick + tickStep
    end

    if state.minY <= 0 and state.maxY >= 0 then
        local _, yZero = toScreen(state.minX, 0)
        for x = GRAPH_X + 1, GRAPH_X + GRAPH_W - 1, 2 do
            term.setCursorPos(x, yZero); term.setTextColor(colors.lightGray); term.setBackgroundColor(colors.black); term.write("-")
        end
        term.setCursorPos(GRAPH_X - 2, yZero)
        term.setTextColor(colors.white); term.setBackgroundColor(colors.black); term.write("0")
    end

    local x0 = 0
    for i, seg in ipairs(state.data.internal_forces) do
        local sx = toScreen(x0, state.minY)
        for y = GRAPH_Y, GRAPH_Y + GRAPH_H, 2 do
            term.setCursorPos(sx, y); term.setTextColor(colors.gray); term.setBackgroundColor(colors.black); term.write("|")
        end
        if i < #state.data.internal_forces then
            term.setCursorPos(sx, GRAPH_Y - 1); term.setTextColor(colors.lightGray); term.write(tostring(i))
        end
        x0 = x0 + seg.L
    end

    x0 = 0
    for i, seg in ipairs(state.data.internal_forces) do
        if state.current == "Ux" then
            local nSub = 20
            local prevSX, prevSY = nil, nil
            for k = 0, nSub do
                local xl = seg.L * k / nSub
                local u = uAtXInSegment(seg, i, xl)
                local sx, sy = toScreen(x0 + xl, u)
                if prevSX then paintutils.drawLine(prevSX, prevSY, sx, sy, colors.lime) end
                prevSX, prevSY = sx, sy
            end
        else
            local yL, yR = segValues(seg, i)
            local sxL, syL = toScreen(x0, yL)
            local sxR, syR = toScreen(x0 + seg.L, yR)
            paintutils.drawLine(sxL, syL, sxR, syR, colors.lime)
            if i < #state.data.internal_forces then
                local nyL = segValues(state.data.internal_forces[i + 1], i + 1)
                local _, syN = toScreen(x0 + seg.L, nyL)
                if syN ~= syR then paintutils.drawLine(sxR, syR, sxR, syN, colors.lime) end
            end
        end
        x0 = x0 + seg.L
    end

    local p = state.points[state.cursorIdx]
    if p then
        local sxSel, sySel = toScreen(p.x, p.y)
        term.setCursorPos(sxSel, sySel); term.setTextColor(colors.red); term.setBackgroundColor(colors.black); term.write("X")
    end

    local x, vals, sides = selectedInfo()
    local info = string.format("Point: x=%.3f", x)
    for i = 1, #vals do
        local label = sides[i]
        if label == "R" then label = "Prev"
        elseif label == "L" then label = "Next" end
        info = info .. string.format("  %s:%.3f", label, vals[i])
    end
    term.setCursorPos(2, INFO_Y); term.setTextColor(colors.white); term.setBackgroundColor(colors.black); term.write(info)

    drawTable(monTable)
end

local function selectNearestKeyOrPoint(screenX)
    local targetX = state.minX + (screenX - GRAPH_X) / GRAPH_W * (state.maxX - state.minX)
    local bestKey, bestKeyD = nil, math.huge
    for kc, idx in ipairs(state.keyIdx) do
        local d = math.abs(state.points[idx].x - targetX)
        if d < bestKeyD then bestKeyD = d; bestKey = kc end
    end
    if bestKey and bestKeyD < (state.maxX - state.minX) * 0.03 then
        state.keyCursor = bestKey
        state.cursorIdx = state.keyIdx[bestKey]
    else
        local best, bestD = 1, math.huge
        for i, p in ipairs(state.points) do
            local d = math.abs(p.x - targetX)
            if d < bestD then bestD = d; best = i end
        end
        state.cursorIdx = best
    end
    drawAll()
end

local function requestBuild(projectName)
    if not rednet then return false, "no rednet" end
    if not rednet.isOpen(MODEM_SIDE) then rednet.open(MODEM_SIDE) end
    rednet.broadcast({event = "open_project", project = projectName}, SYNC_PROTOCOL)
    return true
end

local function wait(seconds)
    local timer = os.startTimer(seconds)
    while true do
        local ev, p1 = os.pullEvent()
        if ev == "timer" and p1 == timer then return end
    end
end

local function cameraDistanceForLength(totalL)
    if totalL <= 5 then return 100
    elseif totalL <= 10 then return 150
    elseif totalL <= 15 then return 180
    else return 212 end
end

local function totalLengthOfData()
    local d = state.data
    if not d or not d.internal_forces then return 0 end
    local t = 0
    for _, seg in ipairs(d.internal_forces) do
        t = t + (tonumber(seg.L) or 0)
    end
    return t
end

local function takeScreenshot(dist, project, step)
    if not http then return false, "HTTP disabled" end
    local body = textutils.serializeJSON({
        dist = dist or 212,
        project = project or "project.json",
        step = step or state.step or 0.5,
    })
    local resp, err = http.post(SCREENSHOT_URL, body, {["Content-Type"] = "application/json"})
    if not resp then return false, tostring(err) end
    local code = resp.getResponseCode and resp.getResponseCode() or 0
    local reply = resp.readAll()
    resp.close()
    return code >= 200 and code < 300, "HTTP " .. code .. " | " .. tostring(reply)
end

local function startBusy(seconds, text)
    state.busy = true
    state.busyUntil = os.clock() + seconds
    state.busyText = text or "Please wait..."
    state.lastBusyDraw = 0
    drawAll()
end

local function stopBusy()
    state.busy = false
    state.busyText = ""
    drawAll()
end

local function main()
    local lastChosen = nil
    local lastModTime = nil

    local function loadFile(path)
        state.data = readResult(path)
        state.projectSigmaMax = tryLoadProjectSigmaMax(path)
        state.cursorIdx = 1
        state.keyCursor = 1
        state.tablePage = 1
        state.points = {}
        state.screen = "main"
        state.reportProject = path:match("([^/]+)_result%.json$") or "?"
        state.reportStatus = nil
        state.constructionReady = false
        state.builtProject = nil
        buildPoints()
        drawAll()
        lastChosen = path
        lastModTime = fs.getModifiedTime and fs.getModifiedTime(path) or nil
    end

    if rednet and not rednet.isOpen(MODEM_SIDE) then rednet.open(MODEM_SIDE) end

    local chosen = pickFile("/data/result")
    if not chosen then print("Cancelled."); return end
    loadFile(chosen)

    while true do
        -- таймер занятости (обновление без блокировки)
        if state.busy then
            local remain = state.busyUntil - os.clock()
            if remain <= 0 then
                state.busy = false
                if state.pendingScreenshot then
                    local p = state.pendingScreenshot
                    state.pendingScreenshot = nil
                    state.reportStatus = "Taking screenshot..."
                    drawAll()
                    local sok, smsg = takeScreenshot(p.dist, p.project, p.step)
                    if sok then
                        state.reportStatus = "Screenshot OK: " .. smsg
                    else
                        state.reportStatus = "Screenshot error: " .. smsg
                    end
                    drawAll()
                else
                    drawAll()
                end
            else
                if os.clock() - (state.lastBusyDraw or 0) > 0.25 then
                    state.lastBusyDraw = os.clock()
                    drawAll()
                end
            end
        end

        if lastChosen and fs.getModifiedTime then
            local mt = fs.getModifiedTime(lastChosen)
            if mt and mt ~= lastModTime then
                loadFile(lastChosen)
            end
        end

        local event, p1, p2, p3 = os.pullEvent()

        if event == "rednet_message" then
            local senderID, message, protocol = p1, p2, p3
            if protocol == SYNC_PROTOCOL and type(message) == "table" then
                if message.event == "built" then
                    state.constructionReady = true
                    state.builtProject = message.project
                    state.reportStatus = "Construction built: " .. tostring(message.project)
                    drawAll()
                elseif message.event == "error" then
                    state.reportStatus = "Error: " .. tostring(message.error)
                    drawAll()
                end
            end
            goto continue
        end

        if state.busy then
            -- блокируем любые клики/клавиши, пока идёт таймер
            goto continue
        end

        if state.screen == "confirm_report" then
            if event == "mouse_click" or event == "monitor_touch" then
                local side = p1
                local mx, my = p2, p3
                if side == "monitor_1" then
                    if my >= 10 and my <= 11 and mx >= 4 and mx <= 18 then
                        local proj = state.reportProject or "Primer5.json"
                        local ok, err = requestBuild(proj)
                        state.screen = "main"
                        if not ok then
                            state.reportStatus = "rednet error: " .. tostring(err)
                            drawAll()
                        else
                            local totalL = totalLengthOfData()
                            local dist = cameraDistanceForLength(totalL)
                            state.pendingScreenshot = {dist = dist, project = proj, step = state.step}
                            startBusy(10, string.format("Building %s (L=%.1f, dist=%d)...", proj, totalL, dist))
                        end
                    elseif my >= 10 and my <= 11 and mx >= 24 and mx <= 38 then
                        state.screen = "main"
                        drawAll()
                    end
                end
            end
            goto continue
        end

        if state.editingStep then
            if event == "key" then
                if p1 == keys.enter or p1 == keys.numPadEnter then
                    local v = tonumber(state.stepInput)
                    if v and v >= MIN_STEP then state.step = v end
                    state.editingStep = false
                    state.stepInput = tostring(state.step)
                    buildPoints()
                    drawAll()
                elseif p1 == keys.backspace then
                    state.stepInput = state.stepInput:sub(1, -2)
                    drawAll()
                elseif p1 == keys.escape then
                    state.editingStep = false
                    state.stepInput = tostring(state.step)
                    drawAll()
                end
            elseif event == "char" then
                if p1:match("%d") or p1 == "." then
                    state.stepInput = state.stepInput .. p1
                    drawAll()
                end
            elseif event == "mouse_click" or event == "monitor_touch" then
                local mx, my = p2, p3
                if not (p1 == "monitor_1" and my >= TABLE_BIG_BTN_Y and my <= TABLE_BIG_BTN_Y + 1) then
                    local v = tonumber(state.stepInput)
                    if v and v >= MIN_STEP then state.step = v end
                    state.editingStep = false
                    state.stepInput = tostring(state.step)
                    buildPoints()
                    drawAll()
                end
            end
        else
            if event == "mouse_click" or event == "monitor_touch" then
                local side = p1
                local mx, my = p2, p3

                if side == "left" then
                    if my >= TAB_Y and my < TAB_Y + TAB_H then
                        if mx >= 2 and mx < 8 then
                            state.current = "Nx"; buildPoints(); drawAll()
                        elseif mx >= 9 and mx < 15 then
                            state.current = "Ux"; buildPoints(); drawAll()
                        elseif mx >= 16 and mx < 22 then
                            state.current = "Sx"; buildPoints(); drawAll()
                        elseif mx >= 24 and mx < 32 then
                            local nf = pickFile("/data/result")
                            if nf then loadFile(nf) else drawAll() end
                        end
                    elseif my >= GRAPH_Y and my <= GRAPH_Y + GRAPH_H and mx >= GRAPH_X and mx <= GRAPH_X + GRAPH_W then
                        state.dragging = true
                        selectNearestKeyOrPoint(mx)
                    end
                elseif side == "monitor_1" then
                    if my >= TABLE_BIG_BTN_Y and my <= TABLE_BIG_BTN_Y + 1
                       and mx >= REPORT_BTN_X and mx <= REPORT_BTN_X + REPORT_BTN_W - 1 then
                        state.reportProject = lastChosen and lastChosen:match("([^/]+)_result%.json$") or "?"
                        state.screen = "confirm_report"
                        drawAll()
                    elseif my >= TABLE_BIG_BTN_Y and my <= TABLE_BIG_BTN_Y + 1
                       and mx >= TABLE_LEFT and mx <= TABLE_LEFT + math.min(USABLE_W, 36) then
                        state.editingStep = true
                        state.stepInput = ""
                        drawAll()
                    elseif my == TH - 1 then
                        if mx >= TABLE_LEFT and mx <= TABLE_LEFT + 8 then
                            state.tablePage = math.max(1, state.tablePage - 1)
                            drawAll()
                        elseif mx >= TW - 10 then
                            state.tablePage = state.tablePage + 1
                            drawAll()
                        end
                    end
                end
            elseif event == "mouse_drag" then
                if state.dragging then selectNearestKeyOrPoint(p2) end
            elseif event == "mouse_up" then
                state.dragging = false
            end
        end

        ::continue::
    end
end

main()