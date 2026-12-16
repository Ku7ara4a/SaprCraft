-- Segment Builder + силы по оси X (всё в одном файле).
-- Запускать на Command Computer с монитором.

------------------------------------------------------------ CONFIG
local config = {
    BLOCKS_PER_L = 30,
    CENTER_X = 0, CENTER_Y = 250, CENTER_Z = 0,
    AREA_UNIT = 25,
    MAX_LENGTH_L = 1000.0, MAX_AREA = 1000.0,
    MIN_LENGTH_L = 0.1, MIN_AREA = 0.5,
    MIN_E = 0.1, MAX_E = 10.0,
    MIN_SIGMA = 0.1, MAX_SIGMA = 10.0,
    MAX_FORCE = 1000.0,
    ARROW_MIN = 5,
    ARROW_MAX = 20,
    DIST_MIN = 3,
    DIST_MAX = 8,
    DIST_THICK = 0,
    DIST_HEAD = 2,
    AUTO_SCALE = true,
    MAX_TOTAL_BLOCKS = 600,
    MAX_SIDE_BLOCKS = 16,
    MAX_FILL_BLOCKS = 30000,
    FILL_CHUNK_BLOCKS = 12000,
    BATCH_SIZE = 24,
    SEGMENTS_FILE = "data/segments.json",
    FORCES_FILE = "data/forces.json",
    MODEL_FILE = "data/model.json",
    MODEM_SIDE = "back",
    SYNC_PROTOCOL = "sapr_sync",
    POSTPROC_ID = 4,
    SERVER_URL = "http://127.0.0.1:8080",
    SERVER_ENDPOINT = "/calculate",
    SERVER_PING = "/",
    SESSION_FILE = "data/session.json",
    AUTOSAVE_WORKING_COPY = true,
}
local COL = {
    bg = colors.black, text = colors.white, field = colors.gray,
    fieldActive = colors.blue, fieldError = colors.red,
    button = colors.lightGray, buttonText = colors.black,
    title = colors.yellow, accent = colors.cyan,
}

------------------------------------------------------------ STATE
local state = {
    segments = {}, nodes = {}, screen = "main",
    form = {length_L = "1.0", area = "1.0", E = "1.0", sigma_max = "1.0",
            activeField = "length_L", fresh = true},
    editId = nil, error = nil, message = nil, messageReturn = "main",
    forces = {point = {}, distributed = {}},
    supports = {left = true, right = false},
    activeFile = nil, pendingFileName = "", fileList = {}, filePage = 1,
    procList = {}, procPage = 1, procResult = nil,
    modified = false,
    confirm = nil, quit = false,
    lastBox = nil,
    fe = nil,
}

------------------------------------------------------------ GEOMETRY
local geometry = {}
local currentScale, currentAreaScale = 1.0, 1.0

function geometry.rawAreaToSide(area)
    local side = math.floor(math.sqrt(area * config.AREA_UNIT) + 0.5)
    if side % 2 == 1 then side = side + 1 end
    return side
end

function geometry.areaToSide(area)
    local side = math.floor(math.sqrt(area * config.AREA_UNIT) * currentAreaScale + 0.5)
    if side % 2 == 1 then side = side + 1 end
    return math.max(2, side)
end

function geometry.totalLengthL(segments)
    local t = 0
    for _, s in ipairs(segments) do t = t + s.length_L end
    return t
end

function geometry.updateScale(segments)
    currentScale, currentAreaScale = 1.0, 1.0
    if not config.AUTO_SCALE then return end

    local desired = geometry.totalLengthL(segments) * config.BLOCKS_PER_L
    if desired > config.MAX_TOTAL_BLOCKS then
        currentScale = config.MAX_TOTAL_BLOCKS / desired
    end

    local maxArea = 0
    for _, s in ipairs(segments) do
        if s.area > maxArea then maxArea = s.area end
    end
    if maxArea > 0 then
        local side = geometry.rawAreaToSide(maxArea)
        if side > config.MAX_SIDE_BLOCKS then
            currentAreaScale = config.MAX_SIDE_BLOCKS / side
        end
    end
end

function geometry.getScale() return currentScale end
function geometry.getAreaScale() return currentAreaScale end

function geometry.lengthToBlocks(length_L)
    return math.max(1, math.floor(length_L * config.BLOCKS_PER_L * currentScale + 0.5))
end

function geometry.totalLengthBlocks(segments)
    local t = 0
    for _, s in ipairs(segments) do t = t + geometry.lengthToBlocks(s.length_L) end
    return t
end

function geometry.segmentStartX(index, segments)
    local left = config.CENTER_X - math.floor(geometry.totalLengthBlocks(segments) / 2)
    for i = 1, index - 1 do left = left + geometry.lengthToBlocks(segments[i].length_L) end
    return left
end

function geometry.buildNodes(segments)
    local nodes = {}
    local acc = -geometry.totalLengthL(segments) / 2
    nodes[1] = {id = 1, x_L = acc}
    for i, s in ipairs(segments) do
        acc = acc + s.length_L
        nodes[i + 1] = {id = i + 1, x_L = acc}
    end
    return nodes
end

function geometry.segmentBox(index, segments)
    local startX = geometry.segmentStartX(index, segments)
    local seg = segments[index]
    local len = geometry.lengthToBlocks(seg.length_L)
    local side = geometry.areaToSide(seg.area)
    local half = math.floor(side / 2)
    return {
        x1 = startX, x2 = startX + len - 1,
        y1 = config.CENTER_Y - half, y2 = config.CENTER_Y + half - 1,
        z1 = config.CENTER_Z - half, z2 = config.CENTER_Z + half - 1,
        side = side,
    }
end

function geometry.nodeBlockX(i, segments)
    local n = #segments
    if i <= n then return geometry.segmentStartX(i, segments) end
    return geometry.segmentBox(n, segments).x2
end

------------------------------------------------------------ STATE helpers
function state.nextId()
    local m = 0
    for _, s in ipairs(state.segments) do if s.id > m then m = s.id end end
    return m + 1
end

function state.getPoint(node)
    for _, p in ipairs(state.forces.point) do
        if p.node == node then return p.F end
    end
    return 0
end

function state.setPoint(node, F)
    local out = {}
    for _, p in ipairs(state.forces.point) do
        if p.node ~= node then out[#out + 1] = p end
    end
    if F ~= 0 then out[#out + 1] = {node = node, F = F} end
    state.forces.point = out
end

function state.getDist(segId)
    for _, d in ipairs(state.forces.distributed) do
        if d.segment == segId then return d.q end
    end
    return 0
end

function state.setDist(segId, q)
    local out = {}
    for _, d in ipairs(state.forces.distributed) do
        if d.segment ~= segId then out[#out + 1] = d end
    end
    if q ~= 0 then out[#out + 1] = {segment = segId, q = q} end
    state.forces.distributed = out
end

function state.pruneForces()
    local n = #state.segments
    local pts, dst = {}, {}
    for _, p in ipairs(state.forces.point) do
        if p.node >= 1 and p.node <= n + 1 then pts[#pts + 1] = p end
    end
    for _, d in ipairs(state.forces.distributed) do
        for _, s in ipairs(state.segments) do
            if s.id == d.segment then dst[#dst + 1] = d break end
        end
    end
    state.forces.point, state.forces.distributed = pts, dst
end

function state.rebuildNodes()
    geometry.updateScale(state.segments)
    state.nodes = geometry.buildNodes(state.segments)
    state.pruneForces()
end

function state.resetForm()
    local f = state.form
    f.length_L, f.area, f.E, f.sigma_max = "1.0", "1.0", "1.0", "1.0"
    f.activeField, f.fresh = "length_L", true
end

function state.formFromSegment(seg)
    local f = state.form
    f.length_L, f.area = tostring(seg.length_L), tostring(seg.area)
    f.E, f.sigma_max = tostring(seg.E), tostring(seg.sigma_max)
    f.activeField, f.fresh = "length_L", true
end

------------------------------------------------------------ STORAGE
local storage = {}

function storage.notifyBuilt(projectName)
    if not rednet then return end
    if not rednet.isOpen(config.MODEM_SIDE) then rednet.open(config.MODEM_SIDE) end
    rednet.broadcast({event = "built", project = projectName}, config.SYNC_PROTOCOL)
end

local function writeFile(path, text)
    if not fs.exists("data") then fs.makeDir("data") end
    local f = fs.open(path, "w")
    if not f then return false end
    f.write(text)
    f.close()
    return true
end

local function readJSON(path)
    if not fs.exists(path) then return nil end
    local f = fs.open(path, "r")
    if not f then return nil end
    local raw = f.readAll()
    f.close()
    return textutils.unserializeJSON(raw)
end

local function buildModel(data)
    local segs = data and data.segments or state.segments
    local sup = data and data.supports or state.supports
    local pts = data and data.point or state.forces.point
    local dst = data and data.distributed or state.forces.distributed
    local function loadF(node)
        for _, p in ipairs(pts) do if p.node == node then return p.F end end
        return 0
    end
    local function loadQ(id)
        for _, d in ipairs(dst) do if d.segment == id then return d.q end end
        return 0
    end

    local n = #segs
    local geo = geometry.buildNodes(segs)
    local nodes, elements, P = {}, {}, {}

    for i = 1, n + 1 do
        local fixed = (i == 1 and sup.left) or (i == n + 1 and sup.right) or false
        local F = loadF(i)
        nodes[i] = {id = i, x_L = geo[i].x_L, fixed = fixed, F = F}
        P[i] = F
    end
    for i, s in ipairs(segs) do
        local q = loadQ(s.id)
        elements[i] = {
            id = i, segment_id = s.id, node_i = i, node_j = i + 1,
            length_L = s.length_L, area = s.area, E = s.E, sigma_max = s.sigma_max,
            k = s.E * s.area / s.length_L, q = q,
        }
        P[i] = P[i] + q * s.length_L / 2
        P[i + 1] = P[i + 1] + q * s.length_L / 2
    end

    return {
        meta = {
            dof = "axial displacement u per node, along X",
            force_sign = "positive = towards +X",
            units = "relative (L, A, E, sigma)",
            total_length_L = geometry.totalLengthL(segs),
        },
        nodes = nodes,
        elements = elements,
        equivalent_nodal_loads = P,
    }
end

local KEY_ORDER = {
    "name", "saved_at", "version", "format", "axis",
    "meta", "dof", "force_sign", "units", "total_length_L", "blocks_per_L", "center",
    "supports", "left", "right",
    "segments", "id", "node", "segment", "segment_id", "node_i", "node_j",
    "x_L", "length_L", "area", "E", "sigma_max", "k", "fixed", "F", "q",
    "forces", "point", "distributed",
    "nodes", "model", "elements", "equivalent_nodal_loads",
    "activeFile", "modified", "lastBox", "x1", "y1", "z1", "x2", "y2", "z2",
}
local KEY_RANK = {}
for i, k in ipairs(KEY_ORDER) do KEY_RANK[k] = i end

local JSON_WIDTH = 88
local JSON_ROW = 170

local function fmtNumber(n)
    if n ~= n or n == math.huge or n == -math.huge then return "null" end
    if n == math.floor(n) and math.abs(n) < 1e15 then return string.format("%d", n) end
    return string.format("%.10g", n)
end

local JSON_ESC = {['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t'}
local function quoteString(str)
    return '"' .. str:gsub('[%c"\\]', function(c)
        return JSON_ESC[c] or string.format("\\u%04x", c:byte())
    end) .. '"'
end

local function sortedKeys(t)
    local keys = {}
    for k in pairs(t) do keys[#keys + 1] = tostring(k) end
    table.sort(keys, function(a, b)
        local ra, rb = KEY_RANK[a] or 1000, KEY_RANK[b] or 1000
        if ra ~= rb then return ra < rb end
        return a < b
    end)
    return keys
end

local function isArray(t) return t[1] ~= nil or next(t) == nil end

local function isFlat(t)
    for _, v in pairs(t) do
        if type(v) == "table" then return false end
    end
    return true
end

local function encodeValue(v, pad)
    local tv = type(v)
    if tv == "boolean" then return tostring(v)
    elseif tv == "number" then return fmtNumber(v)
    elseif tv == "string" then return quoteString(v)
    elseif tv ~= "table" then return "null" end

    local arr = isArray(v)
    local parts = {}
    if arr then
        for i = 1, #v do parts[i] = encodeValue(v[i], pad .. "  ") end
    else
        for _, k in ipairs(sortedKeys(v)) do
            parts[#parts + 1] = quoteString(k) .. ": " .. encodeValue(v[k], pad .. "  ")
        end
    end
    local open, close = arr and "[" or "{", arr and "]" or "}"
    if #parts == 0 then return open .. close end

    local oneLine = open .. table.concat(parts, ", ") .. close
    if isFlat(v) and #pad + #oneLine <= (arr and JSON_WIDTH or JSON_ROW) then return oneLine end

    if arr and isFlat(v) then
        local lines, cur = {}, ""
        for i, part in ipairs(parts) do
            local piece = part .. (i < #parts and "," or "")
            if cur ~= "" and #pad + 2 + #cur + 1 + #piece > JSON_WIDTH then
                lines[#lines + 1] = cur
                cur = piece
            else
                cur = (cur == "") and piece or (cur .. " " .. piece)
            end
        end
        lines[#lines + 1] = cur
        return "[\n" .. pad .. "  " .. table.concat(lines, "\n" .. pad .. "  ") .. "\n" .. pad .. "]"
    end

    return open .. "\n" .. pad .. "  " .. table.concat(parts, ",\n" .. pad .. "  ")
        .. "\n" .. pad .. close
end

local function encodeJSON(value)
    return encodeValue(value, "") .. "\n"
end

local function isNum(v)
    return type(v) == "number" and v == v and v ~= math.huge and v ~= -math.huge
end

local function checkRange(v, lo, hi, label)
    if not isNum(v) then return label .. " is not a number" end
    if v < lo or v > hi then
        return string.format("%s = %s is out of range (%s .. %s)", label, tostring(v), tostring(lo), tostring(hi))
    end
    return nil
end

function storage.validateData(data)
    if type(data) ~= "table" or type(data.segments) ~= "table" then
        return nil, "File is missing or damaged"
    end

    local segs, ids, maxId = {}, {}, 0
    for i, s in ipairs(data.segments) do
        if type(s) ~= "table" then return nil, "Segment " .. i .. ": bad record" end
        local err = checkRange(s.length_L, config.MIN_LENGTH_L, config.MAX_LENGTH_L, "Segment " .. i .. " length")
            or checkRange(s.area, config.MIN_AREA, config.MAX_AREA, "Segment " .. i .. " area")
            or checkRange(s.E, config.MIN_E, config.MAX_E, "Segment " .. i .. " E")
            or checkRange(s.sigma_max, config.MIN_SIGMA, config.MAX_SIGMA, "Segment " .. i .. " sigma")
        if err then return nil, err end
        local id = s.id
        if id ~= nil then
            if not isNum(id) or id ~= math.floor(id) or id < 1 then
                return nil, "Segment " .. i .. ": bad id"
            end
            if ids[id] then return nil, "Segment " .. i .. ": duplicate id " .. id end
            ids[id] = true
            if id > maxId then maxId = id end
        end
        segs[i] = {id = id, length_L = s.length_L, area = s.area, E = s.E, sigma_max = s.sigma_max}
    end
    for _, s in ipairs(segs) do
        if not s.id then maxId = maxId + 1; s.id = maxId; ids[s.id] = true end
    end
    local total = geometry.totalLengthL(segs)
    if total > config.MAX_LENGTH_L then
        return nil, string.format("Total length %.1fL exceeds max %.1fL", total, config.MAX_LENGTH_L)
    end

    local fr = type(data.forces) == "table" and data.forces or data
    if (fr.point ~= nil and type(fr.point) ~= "table")
            or (fr.distributed ~= nil and type(fr.distributed) ~= "table") then
        return nil, "Forces are damaged"
    end

    local pts, usedNode = {}, {}
    for i, p in ipairs(fr.point or {}) do
        if type(p) ~= "table" or not isNum(p.node) or p.node ~= math.floor(p.node)
                or p.node < 1 or p.node > #segs + 1 then
            return nil, "Point force " .. i .. ": bad node"
        end
        local err = checkRange(p.F, -config.MAX_FORCE, config.MAX_FORCE, "Point force " .. i)
        if err then return nil, err end
        if usedNode[p.node] then return nil, "Point force " .. i .. ": node " .. p.node .. " used twice" end
        usedNode[p.node] = true
        if p.F ~= 0 then pts[#pts + 1] = {node = p.node, F = p.F} end
    end

    local dst, usedSeg = {}, {}
    for i, d in ipairs(fr.distributed or {}) do
        if type(d) ~= "table" or not isNum(d.segment) or not ids[d.segment] then
            return nil, "Distributed load " .. i .. ": unknown segment"
        end
        local err = checkRange(d.q, -config.MAX_FORCE, config.MAX_FORCE, "Distributed load " .. i)
        if err then return nil, err end
        if usedSeg[d.segment] then return nil, "Distributed load " .. i .. ": segment used twice" end
        usedSeg[d.segment] = true
        if d.q ~= 0 then dst[#dst + 1] = {segment = d.segment, q = d.q} end
    end

    local sup, notice
    local rawSup = data.supports
    if rawSup == nil then rawSup = fr.supports end
    if rawSup == nil then
        sup = {left = true, right = false}
        notice = "File has no supports: left support enabled"
    elseif type(rawSup) ~= "table" then
        return nil, "Supports are damaged"
    else
        sup = {left = rawSup.left and true or false, right = rawSup.right and true or false}
    end
    if not sup.left and not sup.right then
        return nil, "No support (platform): at least one end must be fixed"
    end

    return {segments = segs, point = pts, distributed = dst, supports = sup, notice = notice}
end

function storage.apply(clean)
    state.segments = clean.segments
    state.forces = {point = clean.point, distributed = clean.distributed}
    state.supports = clean.supports
    state.rebuildNodes()
end

local PROJECT_DIR = "data/projects"
local function cleanProjectName(name)
    name = tostring(name or ""):gsub("%.json$", ""):gsub("[^%w_%-]", "_"):sub(1, 32)
    if name == "" then return nil end
    return name .. ".json"
end
storage.cleanName = cleanProjectName

function storage.projectPath(name) return PROJECT_DIR .. "/" .. name end

function storage.listProjects()
    if not fs.exists(PROJECT_DIR) then fs.makeDir(PROJECT_DIR) end
    local out = {}
    for _, file in ipairs(fs.list(PROJECT_DIR)) do
        if not fs.isDir(PROJECT_DIR .. "/" .. file) and file:match("%.json$") then
            out[#out + 1] = file
        end
    end
    table.sort(out)
    return out
end

function storage.writeSession()
    if not config.AUTOSAVE_WORKING_COPY then return end
    writeFile(config.SESSION_FILE, encodeJSON({
        activeFile = state.activeFile, modified = state.modified, lastBox = state.lastBox,
    }))
end

function storage.writeWorking()
    if not config.AUTOSAVE_WORKING_COPY then return end
    writeFile(config.SEGMENTS_FILE, encodeJSON({
        meta = {blocks_per_L = config.BLOCKS_PER_L,
            center = {config.CENTER_X, config.CENTER_Y, config.CENTER_Z},
            total_length_L = geometry.totalLengthL(state.segments)},
        segments = state.segments, nodes = state.nodes,
    }))
    writeFile(config.FORCES_FILE, encodeJSON({
        axis = "x", point = state.forces.point,
        distributed = state.forces.distributed, supports = state.supports,
    }))
    storage.writeSession()
end

function storage.saveProject(name)
    local safe = cleanProjectName(name)
    if not safe then return false, "Enter a file name" end
    local clean, err = storage.validateData({
        segments = state.segments, forces = state.forces, supports = state.supports})
    if not clean then return false, "Cannot save: " .. tostring(err) end

    if not fs.exists(PROJECT_DIR) then fs.makeDir(PROJECT_DIR) end
    local stamp
    if os.date then
        local ok, d = pcall(os.date, "%Y-%m-%d %H:%M:%S")
        if ok then stamp = d end
    end
    local payload = {
        version = 2,
        name = safe,
        saved_at = stamp,
        supports = state.supports,
        segments = state.segments,
        forces = state.forces,
    }
    if not writeFile(storage.projectPath(safe), encodeJSON(payload)) then
        return false, "Cannot write file"
    end
    state.activeFile = safe
    state.modified = false
    storage.writeWorking()
    return true
end

function storage.loadProject(name)
    local safe = cleanProjectName(name)
    if not safe then return false, "Invalid file name" end
    local data = readJSON(storage.projectPath(safe))
    local clean, err = storage.validateData(data)
    if not clean then return false, "Cannot open: " .. tostring(err) end
    storage.apply(clean)
    state.activeFile = safe
    state.modified = false
    storage.writeWorking()
    return true, clean.notice
end

local TR_UP = {"A", "B", "V", "G", "D", "E", "Zh", "Z", "I", "Y", "K", "L", "M", "N", "O", "P",
    "R", "S", "T", "U", "F", "Kh", "Ts", "Ch", "Sh", "Shch", "'", "Y", "'", "E", "Yu", "Ya"}

local function translit(s)
    local r = tostring(s):gsub("[\192-\223][\128-\191]", function(ch)
        local cp = (ch:byte(1) - 192) * 64 + (ch:byte(2) - 128)
        if cp >= 0x410 and cp <= 0x42F then return TR_UP[cp - 0x40F] end
        if cp >= 0x430 and cp <= 0x44F then return TR_UP[cp - 0x42F]:lower() end
        if cp == 0x401 then return "Yo" end
        if cp == 0x451 then return "yo" end
        return "?"
    end)
    r = r:gsub("[\128-\255]", "?")
    return r
end
storage.translit = translit

local function baseUrl() return (config.SERVER_URL:gsub("/+$", "")) end

local function httpHint(err)
    local low = tostring(err or ""):lower()
    if low:find("permitted") or low:find("not allowed") or low:find("blocked") or low:find("denied") then
        return "Hint: allow this address in the CC:Tweaked http rules (computercraft-server.toml)"
    end
    if low:find("connect") or low:find("refused") then
        return "Hint: is the Python server running at " .. baseUrl() .. " ?"
    end
    return nil
end

local function replyText(text)
    text = tostring(text or "")
    local j = textutils.unserializeJSON(text)
    if type(j) == "table" then
        local m = j.message or j.error or j.detail or j.status
        if m ~= nil then return tostring(m) end
    end
    local trimmed = text:gsub("^%s+", ""):gsub("%s+$", "")
    return trimmed
end

function storage.sendProject(name)
    local safe = cleanProjectName(name)
    if not safe then return false, {"Bad file name"} end
    if not http then return false, {"HTTP API is disabled in the CC:Tweaked config"} end

    local autosaved = false
    if safe == state.activeFile and state.modified then
        local ok, err = storage.saveProject(safe)
        if not ok then return false, {"Auto-save failed: " .. tostring(err), "Nothing was sent"} end
        autosaved = true
    end

    local data = readJSON(storage.projectPath(safe))
    local clean, err = storage.validateData(data)
    if not clean then return false, {"Not sent. File is invalid: " .. tostring(err)} end

    local payload = {
        name = safe, version = 2, saved_at = data.saved_at,
        supports = clean.supports,
        segments = clean.segments,
        forces = {point = clean.point, distributed = clean.distributed},
        nodes = geometry.buildNodes(clean.segments),
        model = buildModel(clean),
    }
    local body = textutils.serializeJSON(payload)
    local url = baseUrl() .. config.SERVER_ENDPOINT
    local tag = safe .. (autosaved and " (saved automatically)" or "")

    local resp, herr, failResp = http.post(url, body, {["Content-Type"] = "application/json"})
    if resp then
        local code = resp.getResponseCode and resp.getResponseCode() or 200
        local reply = translit(replyText(resp.readAll()))
        resp.close()
        if reply == "" then reply = "(empty reply)" end
        return code >= 200 and code < 300, {reply, "HTTP " .. code .. " | " .. tag}
    elseif failResp then
        local code = failResp.getResponseCode and failResp.getResponseCode() or 0
        local reply = translit(replyText(failResp.readAll()))
        failResp.close()
        if reply == "" then reply = "(no message)" end
        return false, {"Server error: " .. reply, "HTTP " .. code .. " | " .. tag}
    end
    local lines = {"Cannot reach server: " .. tostring(herr), tag .. " was NOT sent"}
    local hint = httpHint(herr)
    if hint then lines[#lines + 1] = hint end
    return false, lines
end

function storage.pingServer()
    if not http then return false, {"HTTP API is disabled in the CC:Tweaked config"} end
    local url = baseUrl() .. config.SERVER_PING
    local resp, herr, failResp = http.get(url)
    if resp then
        local code = resp.getResponseCode and resp.getResponseCode() or 200
        resp.close()
        return true, {"Server is reachable", "GET " .. url .. " -> HTTP " .. code}
    elseif failResp then
        local code = failResp.getResponseCode and failResp.getResponseCode() or 0
        failResp.close()
        return true, {"Server is reachable", "GET " .. url .. " -> HTTP " .. code}
    end
    local lines = {"Cannot reach server: " .. tostring(herr), url}
    local hint = httpHint(herr)
    if hint then lines[#lines + 1] = hint end
    return false, lines
end

function storage.saveAll()
    state.modified = true
    storage.writeWorking()
end

function storage.loadAll()
    local seg = readJSON(config.SEGMENTS_FILE)
    local fr = readJSON(config.FORCES_FILE)
    local sess = readJSON(config.SESSION_FILE)
    local err
    if seg then
        local clean, e = storage.validateData({
            segments = seg.segments, forces = fr, supports = fr and fr.supports})
        if clean then
            storage.apply(clean)
        else
            err = "Working copy is damaged (" .. tostring(e) .. "). Starting empty."
        end
    end
    if sess and not err then
        if type(sess.activeFile) == "string" and sess.activeFile:match("^[%w_%-]+%.json$") then
            state.activeFile = sess.activeFile
        end
        state.modified = sess.modified and true or false
        local lb = sess.lastBox
        if type(lb) == "table" and isNum(lb.x1) and isNum(lb.y1) and isNum(lb.z1)
                and isNum(lb.x2) and isNum(lb.y2) and isNum(lb.z2) then
            state.lastBox = {x1 = lb.x1, y1 = lb.y1, z1 = lb.z1, x2 = lb.x2, y2 = lb.y2, z2 = lb.z2}
        end
    end
    state.rebuildNodes()
    return err
end

local builder = {}
local maxLenEver = 0
local synced = false
builder.onBusy = nil

local tracked = {structure = {}, forces = {}}
local currentLayer = "structure"

local pending, taskCmd = 0, {}

local function flush()
    if pending <= 0 then return end
    local timer = os.startTimer(20)
    while pending > 0 do
        local ev, a, ok = os.pullEvent()
        if ev == "task_complete" then
            pending = pending - 1
            if ok == false and taskCmd[a] then print("FAILED: " .. taskCmd[a]) end
            taskCmd[a] = nil
        elseif ev == "timer" and a == timer then
            break
        end
    end
    pending, taskCmd = 0, {}
    os.cancelTimer(timer)
end
builder.flush = flush

local function run(cmd, quiet)
    local id = commands.execAsync(cmd)
    if id and not quiet then taskCmd[id] = cmd end
    pending = pending + 1
    if pending >= config.BATCH_SIZE then flush() end
end

local function fillRaw(x1, y1, z1, x2, y2, z2, block)
    local sx, sy, sz = x2 - x1 + 1, y2 - y1 + 1, z2 - z1 + 1
    if sx <= 0 or sy <= 0 or sz <= 0 then return end
    local quiet = (block == "minecraft:air")
    local fmt = "fill %d %d %d %d %d %d " .. block
    local slab = sy * sz
    local step = math.floor(config.FILL_CHUNK_BLOCKS / slab)
    if step < 1 then
        if slab > config.MAX_FILL_BLOCKS then print("ERROR: cross-section too large!") return end
        step = 1
    end
    if step >= sx then
        run(string.format(fmt, x1, y1, z1, x2, y2, z2), quiet)
    else
        for cx = x1, x2, step do
            run(string.format(fmt, cx, y1, z1, math.min(cx + step - 1, x2), y2, z2), quiet)
        end
    end
end

local function record(x1, y1, z1, x2, y2, z2)
    local r = tracked[currentLayer]
    r[#r + 1] = {x1, y1, z1, x2, y2, z2}
end

local function safeFill(x1, y1, z1, x2, y2, z2, block, norecord)
    if not norecord then record(x1, y1, z1, x2, y2, z2) end
    fillRaw(x1, y1, z1, x2, y2, z2, block)
end

local function clearLayer(layer)
    for _, r in ipairs(tracked[layer]) do
        fillRaw(r[1], r[2], r[3], r[4], r[5], r[6], "minecraft:air")
    end
    tracked[layer] = {}
end

local function updateBox()
    local box
    for _, layer in pairs(tracked) do
        for _, r in ipairs(layer) do
            if not box then
                box = {x1 = r[1], y1 = r[2], z1 = r[3], x2 = r[4], y2 = r[5], z2 = r[6]}
            else
                box.x1 = math.min(box.x1, r[1]); box.y1 = math.min(box.y1, r[2])
                box.z1 = math.min(box.z1, r[3]); box.x2 = math.max(box.x2, r[4])
                box.y2 = math.max(box.y2, r[5]); box.z2 = math.max(box.z2, r[6])
            end
        end
    end
    state.lastBox = box
    storage.writeSession()
end

function builder.buildSegment(index)
    currentLayer = "structure"
    local b = geometry.segmentBox(index, state.segments)
    safeFill(b.x1, b.y1, b.z1, b.x2, b.y2, b.z2, "minecraft:white_concrete")
    for _, e in ipairs({{b.y1, b.z1}, {b.y1, b.z2}, {b.y2, b.z1}, {b.y2, b.z2}}) do
        safeFill(b.x1, e[1], e[2], b.x2, e[1], e[2], "minecraft:black_concrete", true)
    end
    safeFill(b.x1, b.y1, b.z1, b.x1, b.y2, b.z2, "minecraft:gray_concrete", true)
    safeFill(b.x2, b.y1, b.z1, b.x2, b.y2, b.z2, "minecraft:gray_concrete", true)
end

local function arrow(tailX, y, z, dir, len, block, t, h, rec)
    local tip = tailX + dir * len
    if rec then
        record(math.min(tailX, tip), y - t - h, z, math.max(tailX, tip), y + t + h, z)
    end
    safeFill(math.min(tailX, tip), y - t, z, math.max(tailX, tip), y + t, z, block, true)
    for k = 1, h do
        local wx = tip - dir * k
        safeFill(wx, y - t - k, z, wx, y + t + k, z, block, true)
    end
end

local function scaledLen(value, maxValue, minLen, maxLen)
    if maxValue <= 0 then return minLen end
    return math.max(minLen, math.floor(maxLen * math.abs(value) / maxValue + 0.5))
end

function builder.drawForces()
    currentLayer = "forces"
    local segs = state.segments
    local n = #segs
    if n == 0 then return end
    local cy, cz = config.CENTER_Y, config.CENTER_Z

    local sideHalf, maxHalf = {}, 0
    for i = 1, n do
        sideHalf[i] = math.floor(geometry.segmentBox(i, segs).side / 2)
        if sideHalf[i] > maxHalf then maxHalf = sideHalf[i] end
    end
    local zD = cz + maxHalf + 1
    local zP = zD + 3

    local ylo, yhi = cy - maxHalf - 2, cy + maxHalf + 1
    local zlo, zhi = cz - maxHalf - 2, cz + maxHalf + 1
    if state.supports.left then
        local x = geometry.segmentBox(1, segs).x1
        safeFill(x - 2, ylo, zlo, x - 1, yhi, zhi, "minecraft:brown_concrete")
    end
    if state.supports.right then
        local x = geometry.segmentBox(n, segs).x2
        safeFill(x + 1, ylo, zlo, x + 2, yhi, zhi, "minecraft:brown_concrete")
    end

    local maxQ = 0
    for _, d in ipairs(state.forces.distributed) do
        maxQ = math.max(maxQ, math.abs(d.q))
    end
    local reach = config.DIST_THICK + config.DIST_HEAD
    for _, d in ipairs(state.forces.distributed) do
        for i, s in ipairs(segs) do
            if s.id == d.segment then
                local b = geometry.segmentBox(i, segs)
                local dir = d.q > 0 and 1 or -1
                local block = d.q > 0 and "minecraft:orange_concrete" or "minecraft:light_blue_concrete"
                record(b.x1, cy - reach, zD, b.x2, cy + reach, zD)
                safeFill(b.x1, cy, zD, b.x2, cy, zD, block, true)
                local len = math.min(scaledLen(d.q, maxQ, config.DIST_MIN, config.DIST_MAX),
                                     b.x2 - b.x1)
                if len >= config.DIST_HEAD + 1 then
                    local spacing = config.DIST_MAX + 4
                    local px = b.x1
                    while px + len <= b.x2 do
                        if dir == 1 then
                            arrow(px, cy, zD, 1, len, block, config.DIST_THICK, config.DIST_HEAD, false)
                        else
                            arrow(px + len, cy, zD, -1, len, block, config.DIST_THICK, config.DIST_HEAD, false)
                        end
                        px = px + spacing
                    end
                end
            end
        end
    end

    local maxAbs = 0
    for _, p in ipairs(state.forces.point) do
        maxAbs = math.max(maxAbs, math.abs(p.F))
    end
    for _, p in ipairs(state.forces.point) do
        local nx = geometry.nodeBlockX(p.node, segs)
        local half = math.max(sideHalf[p.node - 1] or 0, sideHalf[p.node] or 0)
        if zP - 1 >= cz + half then
            safeFill(nx, cy, cz + half, nx, cy, zP - 1, "minecraft:yellow_concrete")
        end
        local len = scaledLen(p.F, maxAbs, config.ARROW_MIN, config.ARROW_MAX)
        if p.F > 0 then
            arrow(nx, cy, zP, 1, len, "minecraft:red_concrete", 0, 2, true)
        else
            arrow(nx, cy, zP, -1, len, "minecraft:blue_concrete", 0, 2, true)
        end
    end
end

function builder.clearAll()
    if builder.onBusy then builder.onBusy() end
    geometry.updateScale(state.segments)
    maxLenEver = math.max(maxLenEver, geometry.totalLengthBlocks(state.segments))
    if #tracked.structure + #tracked.forces > 0 then
        clearLayer("structure")
        clearLayer("forces")
    elseif state.lastBox then
        local lb = state.lastBox
        fillRaw(lb.x1, lb.y1, lb.z1, lb.x2, lb.y2, lb.z2, "minecraft:air")
    else
        local half = math.max(math.floor(maxLenEver / 2) + 30, 100)
        fillRaw(config.CENTER_X - half, config.CENTER_Y - 20, config.CENTER_Z - 16,
                config.CENTER_X + half, config.CENTER_Y + 20, config.CENTER_Z + 16, "minecraft:air")
    end
    state.lastBox = nil
    synced = true
end

function builder.buildAll()
    for i = 1, #state.segments do builder.buildSegment(i) end
    builder.drawForces()
    flush()
    updateBox()
    if state.activeFile then storage.notifyBuilt(state.activeFile) end
end

function builder.rebuildAll()
    builder.clearAll()
    builder.buildAll()
end

function builder.rebuildForces()
    if not synced then builder.rebuildAll() return end
    if builder.onBusy then builder.onBusy() end
    clearLayer("forces")
    builder.drawForces()
    flush()
    updateBox()
end

------------------------------------------------------------ VALIDATE
local function checkNumber(str, min, max, name)
    if not str or str == "" or str == "." then return false, name .. " is empty" end
    if not str:match("^%d*%.?%d*$") then return false, name .. " must be a positive number" end
    local n = tonumber(str)
    if not n or n ~= n or n == math.huge then return false, name .. " is not a number" end
    if n < min then return false, name .. " must be >= " .. min end
    if n > max then return false, name .. " must be <= " .. max end
    return true, n
end

local function validateForm(isNew)
    local f = state.form
    local ok, length = checkNumber(f.length_L, config.MIN_LENGTH_L, config.MAX_LENGTH_L, "Length")
    if not ok then return false, length end
    local ok2, area = checkNumber(f.area, config.MIN_AREA, config.MAX_AREA, "Area")
    if not ok2 then return false, area end
    local ok3, E = checkNumber(f.E, config.MIN_E, config.MAX_E, "E")
    if not ok3 then return false, E end
    local ok4, sigma = checkNumber(f.sigma_max, config.MIN_SIGMA, config.MAX_SIGMA, "Sigma")
    if not ok4 then return false, sigma end

    local total = geometry.totalLengthL(state.segments)
    if isNew then
        total = total + length
    else
        for _, s in ipairs(state.segments) do
            if s.id == state.editId then total = total - s.length_L + length break end
        end
    end
    if total > config.MAX_LENGTH_L then
        return false, string.format("Total length would be %.1fL (max %.1fL)", total, config.MAX_LENGTH_L)
    end
    if not config.AUTO_SCALE and geometry.rawAreaToSide(area) > config.MAX_SIDE_BLOCKS then
        return false, "Side too big. Enable AUTO_SCALE or reduce area."
    end
    return true, {length_L = length, area = area, E = E, sigma_max = sigma}
end

------------------------------------------------------------ LAYOUT
local KEYS = {"1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "."}
local PROC_PAGE = 7
local FILE_PAGE = 10

local function mainLayout()
    local y = 11 + math.max(#state.segments, 1)
    return {
        sep1 = y + 1, actions = y + 2, sep2 = y + 10, procLabel = y + 11, sep3 = y + 14,
        add    = {x1 = 5,  y1 = y + 4, x2 = 28, y2 = y + 4},
        edit   = {x1 = 33, y1 = y + 4, x2 = 56, y2 = y + 4},
        remove = {x1 = 5,  y1 = y + 5, x2 = 28, y2 = y + 5},
        clear  = {x1 = 5,  y1 = y + 8, x2 = 28, y2 = y + 8},
        save   = {x1 = 5,  y1 = y + 6, x2 = 28, y2 = y + 6},
        forces = {x1 = 33, y1 = y + 6, x2 = 56, y2 = y + 6},
        files  = {x1 = 33, y1 = y + 8, x2 = 56, y2 = y + 8},
        processor = {x1 = 5, y1 = y + 12, x2 = 28, y2 = y + 12},
    }
end

local function forcesLayout()
    local rows = #state.segments + 1
    local supY = 6 + rows + 1
    return {
        supY = supY,
        sup_left  = {x1 = 5,  y1 = supY, x2 = 28, y2 = supY},
        sup_right = {x1 = 33, y1 = supY, x2 = 56, y2 = supY},
        reset = {x1 = 5,  y1 = supY + 2, x2 = 28, y2 = supY + 2},
        back  = {x1 = 33, y1 = supY + 2, x2 = 46, y2 = supY + 2},
        sepY = supY + 4,
    }
end

local function addKeyboard(b)
    local kx = 5
    for _, k in ipairs(KEYS) do
        b["key_" .. k] = {x1 = kx, y1 = 15, x2 = kx + 3, y2 = 15}
        kx = kx + 5
    end
    b.del    = {x1 = 5,  y1 = 17, x2 = 14, y2 = 17}
    b.ok     = {x1 = 17, y1 = 17, x2 = 26, y2 = 17}
    b.cancel = {x1 = 29, y1 = 17, x2 = 42, y2 = 17}
end

local NAME_KEY_ROWS = {
    {"Q","W","E","R","T","Y","U","I","O","P"},
    {"A","S","D","F","G","H","J","K","L"},
    {"Z","X","C","V","B","N","M","_","-"},
    {"1","2","3","4","5","6","7","8","9","0"},
}
local function addNameKeyboard(b)
    for r, keysRow in ipairs(NAME_KEY_ROWS) do
        local offset = (#keysRow == 9) and 3 or 0
        for i, key in ipairs(keysRow) do
            local x = 3 + offset + (i - 1) * 7
            local y = 9 + r
            b["name_key_" .. key] = {x1 = x, y1 = y, x2 = x + 4, y2 = y}
        end
    end
    b.name_backspace = {x1 = 3, y1 = 18, x2 = 21, y2 = 18}
    b.name_save      = {x1 = 24, y1 = 18, x2 = 43, y2 = 18}
    b.name_cancel    = {x1 = 46, y1 = 18, x2 = 64, y2 = 18}
end

local function getButtons()
    local b = {}
    local sc = state.screen
    if sc == "main" then
        local L = mainLayout()
        b.add, b.edit, b.remove, b.clear, b.save, b.forces, b.files, b.processor =
            L.add, L.edit, L.remove, L.clear, L.save, L.forces, L.files, L.processor
    elseif sc == "add" or sc == "edit" then
        b.field_length = {x1 = 3, y1 = 5, x2 = 37, y2 = 5}
        b.field_area   = {x1 = 3, y1 = 6, x2 = 37, y2 = 6}
        b.field_E      = {x1 = 3, y1 = 7, x2 = 37, y2 = 7}
        b.field_sigma  = {x1 = 3, y1 = 8, x2 = 37, y2 = 8}
        addKeyboard(b)
    elseif sc == "edit_select" then
        for i = 1, #state.segments do
            b["seg_" .. i] = {x1 = 5, y1 = 6 + i, x2 = 64, y2 = 6 + i}
        end
        local cy = 9 + #state.segments
        b.cancel = {x1 = 5, y1 = cy, x2 = 18, y2 = cy}
    elseif sc == "forces" then
        for i = 1, #state.segments + 1 do
            b["node_" .. i] = {x1 = 5, y1 = 5 + i, x2 = 37, y2 = 5 + i}
        end
        for i = 1, #state.segments do
            b["fseg_" .. i] = {x1 = 40, y1 = 5 + i, x2 = 77, y2 = 5 + i}
        end
        local L = forcesLayout()
        b.sup_left, b.sup_right, b.reset, b.back = L.sup_left, L.sup_right, L.reset, L.back
    elseif sc == "force_edit" then
        addKeyboard(b)
        b.sign = {x1 = 3,  y1 = 7,  x2 = 30, y2 = 7}
        b.zero = {x1 = 45, y1 = 17, x2 = 56, y2 = 17}
    elseif sc == "files" then
        b.save_as = {x1 = 5, y1 = 7, x2 = 35, y2 = 7}
        b.save_file = {x1 = 5, y1 = 9, x2 = 35, y2 = 9}
        b.open_file = {x1 = 5, y1 = 11, x2 = 35, y2 = 11}
        b.back = {x1 = 5, y1 = 14, x2 = 20, y2 = 14}
    elseif sc == "open_file" then
        local first = (state.filePage - 1) * FILE_PAGE
        for i = 1, FILE_PAGE do
            if state.fileList[first + i] then
                local y = 5 + (i - 1) * 3
                b["file_" .. i] = {x1 = 5, y1 = y, x2 = 52, y2 = y + 1}
            end
        end
        b.prev = {x1 = 5,  y1 = 37, x2 = 18, y2 = 38}
        b.next = {x1 = 21, y1 = 37, x2 = 34, y2 = 38}
        b.back = {x1 = 5,  y1 = 40, x2 = 22, y2 = 41}
    elseif sc == "processor" then
        local first = (state.procPage - 1) * PROC_PAGE
        for i = 1, PROC_PAGE do
            if state.procList[first + i] then
                local y = 7 + (i - 1) * 3
                b["pf_" .. i] = {x1 = 5, y1 = y, x2 = 52, y2 = y + 1}
            end
        end
        b.prev = {x1 = 5,  y1 = 31, x2 = 18, y2 = 32}
        b.next = {x1 = 21, y1 = 31, x2 = 34, y2 = 32}
        b.ping = {x1 = 5,  y1 = 38, x2 = 30, y2 = 39}
        b.back = {x1 = 35, y1 = 38, x2 = 52, y2 = 39}
    elseif sc == "file_name" then
        addNameKeyboard(b)
    elseif sc == "confirm_clear" or sc == "confirm" then
        b.yes = {x1 = 5,  y1 = 11, x2 = 24, y2 = 11}
        b.no  = {x1 = 45, y1 = 11, x2 = 58, y2 = 11}
    elseif sc == "message" then
        b.ok = {x1 = 5, y1 = 11, x2 = 16, y2 = 11}
    end
    return b
end

------------------------------------------------------------ UI
local ui = {}
local monitor, W = nil, 79

local function writeAt(x, y, text, fg, bg)
    monitor.setTextColor(fg or COL.text)
    monitor.setBackgroundColor(bg or COL.bg)
    monitor.setCursorPos(x, y)
    monitor.write(text)
end

local function drawButton(x, y, w, label, bg, fg)
    local padded = (" " .. label .. string.rep(" ", w)):sub(1, w)
    writeAt(x, y, padded, fg or COL.buttonText, bg or COL.button)
end

local function header(title)
    monitor.setBackgroundColor(COL.bg)
    monitor.clear()
    writeAt(1, 1, string.rep("=", W), COL.title)
    writeAt(1, 2, string.rep(" ", 26) .. title, COL.title)
    writeAt(1, 3, string.rep("=", W), COL.title)
end

local function drawKeyboard()
    writeAt(1, 13, string.rep("-", W))
    writeAt(3, 14, "KEYBOARD:", COL.accent)
    local kx = 5
    for _, k in ipairs(KEYS) do
        drawButton(kx, 15, 4, k)
        kx = kx + 5
    end
    drawButton(5, 17, 10, "[ DEL ]")
    drawButton(17, 17, 10, "[ OK ]")
    drawButton(29, 17, 14, "[ Cancel ]")
    writeAt(1, 19, string.rep("-", W))
end

local function segLabel(i, s)
    local box = geometry.segmentBox(i, state.segments)
    return string.format("[%d]  L=%.1fL  A=%.1f  E=%.1f  S=%.1f  ->  %d blk, side=%d",
        s.id, s.length_L, s.area, s.E, s.sigma_max, box.x2 - box.x1 + 1, box.side)
end

local function yn(v) return v and "YES" or "no" end

function ui.drawMain()
    geometry.updateScale(state.segments)
    header("SEGMENT BUILDER")

    writeAt(3, 5, string.format("Center: (%d, %d, %d)", config.CENTER_X, config.CENTER_Y, config.CENTER_Z))
    writeAt(3, 6, "Segments: " .. #state.segments)
    writeAt(3, 7, string.format("Loads: %d point, %d distr.", #state.forces.point, #state.forces.distributed))
    writeAt(3, 8, string.format("Fixed: left=%s right=%s", yn(state.supports.left), yn(state.supports.right)))
    writeAt(3, 4, "File: " .. (state.activeFile or "(not selected)"):sub(1, 30)
        .. (state.modified and " *" or ""), COL.accent)
    writeAt(40, 5, string.format("Total: %.1fL (%d blocks)",
        geometry.totalLengthL(state.segments), geometry.totalLengthBlocks(state.segments)))
    writeAt(40, 6, string.format("Max: %.0fL / %.0fA", config.MAX_LENGTH_L, config.MAX_AREA))

    local sc, asc = geometry.getScale(), geometry.getAreaScale()
    if sc < 1.0 then
        writeAt(40, 7, string.format("Scale L: 1 blk = %.2fL", 1.0 / (config.BLOCKS_PER_L * sc)))
    end
    if asc < 1.0 then
        writeAt(40, 8, string.format("Scale A: 1 blk = %.2fA", 1.0 / (asc * asc)))
    end

    writeAt(1, 9, string.rep("-", W))
    writeAt(3, 10, "SEGMENTS:", COL.accent)
    if #state.segments == 0 then
        writeAt(5, 11, "(none)")
    else
        for i, s in ipairs(state.segments) do
            writeAt(3, 10 + i, segLabel(i, s))
        end
    end

    local L = mainLayout()
    writeAt(1, L.sep1, string.rep("-", W))
    writeAt(3, L.actions, "ACTIONS:", COL.accent)
    drawButton(L.add.x1, L.add.y1, 24, "[ + Add Segment ]")
    drawButton(L.edit.x1, L.edit.y1, 24, "[ Edit Segment ]")
    drawButton(L.remove.x1, L.remove.y1, 24, "[ - Remove Last ]")
    drawButton(L.clear.x1, L.clear.y1, 24, "[ Clear All ]", colors.red, colors.white)
    drawButton(L.save.x1, L.save.y1, 24, "[ Exit ]")
    drawButton(L.forces.x1, L.forces.y1, 24, "[ Forces (X axis) ]")
    drawButton(L.files.x1, L.files.y1, 24, "[ Project files ]")
    writeAt(1, L.sep2, string.rep("-", W))
    writeAt(3, L.procLabel, "PROCESSOR:", COL.accent)
    drawButton(L.processor.x1, L.processor.y1, 24, "[ Send to processor ]")
    writeAt(1, L.sep3, string.rep("-", W))
end

function ui.drawForm(title)
    header(title)
    local fields = {{"Length (L):", "length_L"}, {"Area (A):", "area"}, {"E:", "E"}, {"Sigma:", "sigma_max"}}
    for i, f in ipairs(fields) do
        local y = 4 + i
        writeAt(3, y, f[1])
        local bg = (state.form.activeField == f[2]) and COL.fieldActive or COL.field
        writeAt(20, y, (" " .. (state.form[f[2]] or "") .. string.rep(" ", 18)):sub(1, 18), COL.text, bg)
    end
    writeAt(3, 10, string.format("Valid: L=0.1..%.0f, A=0.5..%.0f, E=0.1..10, S=0.1..10",
        config.MAX_LENGTH_L, config.MAX_AREA), COL.accent)
    if state.error then
        writeAt(3, 11, "! " .. state.error:sub(1, 70), COL.fieldError)
    end
    drawKeyboard()
end

function ui.drawEditSelect()
    header("EDIT SEGMENT")
    writeAt(3, 5, "Select segment to edit:")
    for i, s in ipairs(state.segments) do
        drawButton(5, 6 + i, 60, segLabel(i, s))
    end
    drawButton(5, 9 + #state.segments, 14, "[ Cancel ]")
end

function ui.drawForces()
    header("FORCES (X axis only)")
    writeAt(3, 4, "Click a node (point force F) or a segment (distributed q). + = towards +X", COL.accent)
    writeAt(5, 5, "Nodes:", COL.accent)
    writeAt(40, 5, "Segments:", COL.accent)
    for i, node in ipairs(state.nodes) do
        drawButton(5, 5 + i, 33, string.format("N%d x=%.1fL bx=%d F=%+.1f", i, node.x_L,
            geometry.nodeBlockX(i, state.segments), state.getPoint(i)))
    end
    for i, s in ipairs(state.segments) do
        drawButton(40, 5 + i, 38, string.format("S%d  L=%.1fL  q=%+.2f", i, s.length_L, state.getDist(s.id)))
    end
    local L = forcesLayout()
    drawButton(L.sup_left.x1, L.supY, 24, "Left fixed: " .. yn(state.supports.left))
    drawButton(L.sup_right.x1, L.supY, 24, "Right fixed: " .. yn(state.supports.right))
    writeAt(5, L.supY + 1, "At least one support (platform) must stay fixed", COL.accent)
    drawButton(L.reset.x1, L.reset.y1, 24, "[ Reset all loads ]")
    drawButton(L.back.x1, L.back.y1, 14, "[ Back ]")
    writeAt(1, L.sepY, string.rep("-", W))
    writeAt(3, L.sepY + 1, "Files: data/segments.json, data/forces.json, data/model.json")
end

function ui.drawForceEdit()
    local fe = state.fe
    if fe.kind == "point" then
        header("POINT FORCE  node " .. fe.idx)
    else
        header("DISTRIBUTED LOAD  segment " .. fe.idx)
    end
    writeAt(3, 5, fe.kind == "point" and "F (module):" or "q (module):")
    writeAt(20, 5, (" " .. fe.text .. string.rep(" ", 18)):sub(1, 18), COL.text, COL.fieldActive)
    drawButton(3, 7, 28, fe.neg and "Direction: -X (left)" or "Direction: +X (right)")
    writeAt(3, 10, string.format("Valid: 0..%.0f (relative units)", config.MAX_FORCE), COL.accent)
    if fe.error then writeAt(3, 11, "! " .. fe.error:sub(1, 70), COL.fieldError) end
    drawKeyboard()
    drawButton(45, 17, 12, "[ Zero ]")
end

function ui.drawFiles()
    header("PROJECT FILES")
    writeAt(3, 5, "Current: " .. (state.activeFile or "(not selected)")
        .. (state.modified and "   (unsaved changes)" or ""), COL.accent)
    drawButton(5, 7, 31, "[ Save as... ]")
    drawButton(5, 9, 31, "[ Save ]")
    drawButton(5, 11, 31, "[ Open ]")
    drawButton(5, 14, 16, "[ Back ]")
end

function ui.drawOpenFile()
    header("OPEN PROJECT")
    writeAt(3, 4, "Select a project:")
    if #state.fileList == 0 then
        writeAt(5, 7, "(No saved projects)")
    end

    local first = (state.filePage - 1) * FILE_PAGE
    for i = 1, FILE_PAGE do
        local file = state.fileList[first + i]
        if file then
            local y = 5 + (i - 1) * 3
            local label = string.format("%2d. %s", first + i, file)
            drawButton(5, y, 48, label)
            drawButton(5, y + 1, 48, "")
        end
    end

    local pages = math.max(1, math.ceil(#state.fileList / FILE_PAGE))
    drawButton(5, 37, 14, "[ < Prev ]")
    drawButton(21, 37, 14, "[ Next > ]")
    writeAt(37, 37, string.format("Page %d/%d", state.filePage, pages))
    drawButton(5, 40, 18, "[ Back ]")
end

function ui.drawFileName()
    header("SAVE PROJECT AS")
    writeAt(3, 5, "Tap letters, numbers, _ or - to name this project:")
    writeAt(3, 7, (state.pendingFileName .. string.rep(" ", 40)):sub(1, 40), COL.text, COL.fieldActive)
    for r, keysRow in ipairs(NAME_KEY_ROWS) do
        local offset = (#keysRow == 9) and 3 or 0
        for i, key in ipairs(keysRow) do
            local x = 3 + offset + (i - 1) * 7
            drawButton(x, 9 + r, 5, "[" .. key .. "]")
        end
    end
    drawButton(3, 18, 19, "[ Backspace ]")
    drawButton(24, 18, 20, "[ Save project ]")
    drawButton(46, 18, 19, "[ Cancel ]")
end

function ui.drawConfirmGeneric()
    header("CONFIRM")
    for i, line in ipairs(state.confirm.lines) do
        writeAt(3, 5 + i, line, i == 1 and COL.fieldError or COL.text)
    end
    writeAt(1, 10, string.rep("-", W))
    drawButton(5, 11, 20, "[ YES ]", colors.red, colors.white)
    drawButton(45, 11, 14, "[ Cancel ]")
end

function ui.drawConfirm()
    header("CONFIRM")
    writeAt(3, 6, "Delete ALL segments, forces and the built structure?", COL.fieldError)
    writeAt(3, 7, "This cannot be undone.")
    writeAt(1, 10, string.rep("-", W))
    drawButton(5, 11, 20, "[ YES, DELETE ]", colors.red, colors.white)
    drawButton(45, 11, 14, "[ Cancel ]")
end

function ui.drawMessage()
    header("MESSAGE")
    local msg, row = state.message or "", 6
    while #msg > 0 and row <= 8 do
        writeAt(3, row, msg:sub(1, 72))
        msg = msg:sub(73)
        row = row + 1
    end
    writeAt(1, 10, string.rep("-", W))
    drawButton(5, 11, 12, "[ OK ]")
end

local function wrapLines(lines, width, maxLines)
    local out = {}
    for _, line in ipairs(lines) do
        line = tostring(line)
        repeat
            out[#out + 1] = line:sub(1, width)
            line = line:sub(width + 1)
        until line == ""
    end
    while #out > maxLines do table.remove(out) end
    return out
end

function ui.drawProcessor()
    header("PROCESSOR")
    writeAt(3, 4, "Server: " .. config.SERVER_URL .. config.SERVER_ENDPOINT, COL.accent)
    writeAt(3, 5, "Current: " .. (state.activeFile or "(not selected)")
        .. (state.modified and "   (unsaved changes)" or ""))
    writeAt(3, 6, "Tap a project: it is saved and sent")

    if #state.procList == 0 then
        writeAt(5, 8, "(No saved projects - use Project files > Save as)")
    end

    local first = (state.procPage - 1) * PROC_PAGE
    for i = 1, PROC_PAGE do
        local file = state.procList[first + i]
        if file then
            local y = 7 + (i - 1) * 3
            local mark = ""
            if file == state.activeFile then
                mark = state.modified and " * unsaved" or " (current)"
            end
            drawButton(5, y, 48, string.format("%2d. %s%s", first + i, file, mark))
            drawButton(5, y + 1, 48, "")
        end
    end

    local pages = math.max(1, math.ceil(#state.procList / PROC_PAGE))
    drawButton(5, 31, 14, "[ < Prev ]")
    drawButton(21, 31, 14, "[ Next > ]")
    writeAt(37, 31, string.format("Page %d/%d", state.procPage, pages))

    writeAt(1, 34, string.rep("-", W))
    writeAt(3, 35, "Result:", COL.accent)
    local r = state.procResult
    if r then
        local color = (r.ok == nil) and colors.yellow or (r.ok and colors.lime or COL.fieldError)
        for i, line in ipairs(wrapLines(r.lines, 72, 8)) do
            writeAt(3, 35 + i, line, color)
        end
    end
    drawButton(5, 38, 26, "[ Check connection ]")
    drawButton(35, 38, 18, "[ Back ]")
end

function ui.drawBusy()
    writeAt(math.max(1, W - 13), 1, " BUILDING... ", colors.black, colors.yellow)
end

function ui.draw()
    geometry.updateScale(state.segments)
    local sc = state.screen
    if sc == "main" then ui.drawMain()
    elseif sc == "add" then ui.drawForm("NEW SEGMENT")
    elseif sc == "edit" then ui.drawForm("EDIT SEGMENT #" .. (state.editId or "?"))
    elseif sc == "edit_select" then ui.drawEditSelect()
    elseif sc == "forces" then ui.drawForces()
    elseif sc == "force_edit" then ui.drawForceEdit()
    elseif sc == "files" then ui.drawFiles()
    elseif sc == "open_file" then ui.drawOpenFile()
    elseif sc == "file_name" then ui.drawFileName()
    elseif sc == "processor" then ui.drawProcessor()
    elseif sc == "confirm" then ui.drawConfirmGeneric()
    elseif sc == "confirm_clear" then ui.drawConfirm()
    elseif sc == "message" then ui.drawMessage()
    end
end

------------------------------------------------------------ INPUT
local input = {}

local function inButton(x, y, b)
    return b and x >= b.x1 and x <= b.x2 and y >= b.y1 and y <= b.y2
end

local function appendChar(t, key, ch)
    local cur = t.fresh and "" or (t[key] or "")
    t.fresh = false
    if ch == "." and cur:find(".", 1, true) then t[key] = cur return end
    if #cur >= 10 then t[key] = cur return end
    t[key] = cur .. ch
end

local function backspace(t, key)
    if t.fresh then
        t[key] = ""
        t.fresh = false
        return
    end
    t[key] = (t[key] or ""):sub(1, -2)
end

local function pressKeys(x, y, b, t, key)
    for _, k in ipairs(KEYS) do
        if inButton(x, y, b["key_" .. k]) then appendChar(t, key, k) return true end
    end
    return false
end

local function selectField(name)
    state.form.activeField = name
    state.form.fresh = true
end

local function saveForm(isNew)
    local ok, result = validateForm(isNew)
    if not ok then state.error = result return false end
    state.error = nil
    if isNew then
        table.insert(state.segments, {
            id = state.nextId(), length_L = result.length_L, area = result.area,
            E = result.E, sigma_max = result.sigma_max,
        })
    else
        for _, s in ipairs(state.segments) do
            if s.id == state.editId then
                s.length_L, s.area, s.E, s.sigma_max =
                    result.length_L, result.area, result.E, result.sigma_max
                break
            end
        end
    end
    state.rebuildNodes()
    storage.saveAll()
    builder.rebuildAll()
    return true
end

local function startForceEdit(kind, idx)
    local cur
    if kind == "point" then
        cur = state.getPoint(idx)
    else
        cur = state.getDist(state.segments[idx].id)
    end
    state.fe = {kind = kind, idx = idx, text = tostring(math.abs(cur)),
                neg = cur < 0, fresh = true, error = nil}
    state.screen = "force_edit"
end

local function commitForce(zero)
    local fe = state.fe
    local v = 0
    if not zero then
        local ok, res = checkNumber(fe.text, 0, config.MAX_FORCE, "Value")
        if not ok then fe.error = res return false end
        v = fe.neg and -res or res
    end
    if fe.kind == "point" then
        state.setPoint(fe.idx, v)
    else
        local s = state.segments[fe.idx]
        if s then state.setDist(s.id, v) end
    end
    storage.saveAll()
    builder.rebuildForces()
    return true
end

local function showMessage(text, ret)
    state.message, state.messageReturn, state.screen = text, ret, "message"
end

local function askConfirm(lines, yesFn, back)
    state.confirm = {lines = lines, yes = yesFn, back = back}
    state.screen = "confirm"
end

local function doOpen(file)
    local ok, info = storage.loadProject(file)
    if not ok then showMessage(info, "open_file") return end
    builder.rebuildAll()
    if info then showMessage(info, "main") else state.screen = "main" end
end

local function doSaveProject(name)
    local ok, err = storage.saveProject(name)
    if ok then showMessage("Saved: " .. state.activeFile, "files")
    else showMessage(err, "file_name") end
end

local function toggleSupport(side)
    local other = (side == "left") and "right" or "left"
    if state.supports[side] and not state.supports[other] then
        showMessage("At least one support (platform) must stay fixed!", "forces")
        return
    end
    state.supports[side] = not state.supports[side]
    storage.saveAll()
    builder.rebuildForces()
end

function input.handleKey(keyCode)
    local sc = state.screen

    if sc == "add" or sc == "edit" then
        if keyCode == keys.backspace then
            backspace(state.form, state.form.activeField)
        elseif keyCode == keys.enter or keyCode == keys.numPadEnter then
            if saveForm(sc == "add") then state.screen = "main" end
        end
        ui.draw()
        return true
    end

    if sc == "force_edit" then
        if keyCode == keys.backspace then
            backspace(state.fe, "text")
        elseif keyCode == keys.enter or keyCode == keys.numPadEnter then
            if commitForce(false) then state.screen = "forces" end
        end
        ui.draw()
        return true
    end

    if sc == "file_name" then
        if keyCode == keys.backspace then
            state.pendingFileName = state.pendingFileName:sub(1, -2)
        elseif keyCode == keys.enter or keyCode == keys.numPadEnter then
            local name = state.pendingFileName
            local safe = storage.cleanName(name)
            if not safe then
                showMessage("Enter a file name", "file_name")
            elseif fs.exists(storage.projectPath(safe)) and safe ~= state.activeFile then
                askConfirm({"Project '" .. safe .. "' already exists.", "Overwrite it?"},
                    function() doSaveProject(name) end, "file_name")
            else
                doSaveProject(name)
            end
        elseif keyCode == keys.escape then
            state.screen = "files"
        end
        ui.draw()
        return true
    end

    if keyCode == keys.escape then
        if sc == "add" or sc == "edit" or sc == "force_edit" or sc == "file_name" then
            state.screen = "main"
            ui.draw()
            return true
        end
    end

    return true
end

function input.handleChar(char)
    local sc = state.screen

    if sc == "add" or sc == "edit" then
        if char:match("^[%d%.]$") then
            appendChar(state.form, state.form.activeField, char)
            ui.draw()
        end
        return true
    elseif sc == "force_edit" then
        if char:match("^[%d%.]$") then
            appendChar(state.fe, "text", char)
            ui.draw()
        end
        return true
    elseif sc == "file_name" then
        local upper = char:upper()
        if upper:match("^[A-Z0-9_%-]$") then
            if #state.pendingFileName < 32 then
                state.pendingFileName = state.pendingFileName .. upper
                ui.draw()
            end
        end
        return true
    end

    return true
end

local function sendSelected(file)
    state.procResult = {ok = nil, lines = {"Sending " .. file .. " ..."}}
    ui.draw()
    local ok, lines = storage.sendProject(file)
    state.procResult = {ok = ok, lines = lines}
end

function input.handleClick(x, y)
    local b = getButtons()
    local sc = state.screen

    if sc == "main" then
        if inButton(x, y, b.add) then
            state.resetForm(); state.error = nil; state.screen = "add"
        elseif inButton(x, y, b.edit) then
            if #state.segments == 0 then
                state.message, state.messageReturn, state.screen = "No segments to edit!", "main", "message"
            else
                state.screen = "edit_select"
            end
        elseif inButton(x, y, b.forces) then
            if #state.segments == 0 then
                state.message, state.messageReturn, state.screen = "Add a segment first!", "main", "message"
            else
                state.screen = "forces"
            end
        elseif inButton(x, y, b.files) then
            state.screen = "files"
        elseif inButton(x, y, b.processor) then
            state.procList = storage.listProjects()
            state.procPage = 1
            state.procResult = nil
            state.screen = "processor"
        elseif inButton(x, y, b.remove) then
            if #state.segments > 0 then
                builder.clearAll()
                table.remove(state.segments)
                state.rebuildNodes()
                storage.saveAll()
                builder.buildAll()
            end
        elseif inButton(x, y, b.clear) then
            state.screen = "confirm_clear"
        elseif inButton(x, y, b.save) then
            if state.modified and (state.activeFile or #state.segments > 0) then
                local lines = {"Project has unsaved changes!", "Exit without saving to a project file?"}
                if config.AUTOSAVE_WORKING_COPY then
                    lines[3] = "(a working copy is kept for the next start)"
                end
                askConfirm(lines, function() state.quit = true end, "main")
            else
                return false
            end
        end
        ui.draw()
        return true
    end

    if sc == "add" or sc == "edit" then
        if inButton(x, y, b.field_length) then selectField("length_L")
        elseif inButton(x, y, b.field_area) then selectField("area")
        elseif inButton(x, y, b.field_E) then selectField("E")
        elseif inButton(x, y, b.field_sigma) then selectField("sigma_max")
        elseif inButton(x, y, b.del) then backspace(state.form, state.form.activeField)
        elseif inButton(x, y, b.ok) then
            if saveForm(sc == "add") then state.screen = "main" end
        elseif inButton(x, y, b.cancel) then
            state.error = nil; state.screen = "main"
        else
            pressKeys(x, y, b, state.form, state.form.activeField)
        end
        ui.draw()
        return true
    end

    if sc == "edit_select" then
        for i, s in ipairs(state.segments) do
            if inButton(x, y, b["seg_" .. i]) then
                state.editId = s.id
                state.formFromSegment(s)
                state.error = nil
                state.screen = "edit"
                break
            end
        end
        if inButton(x, y, b.cancel) then state.screen = "main" end
        ui.draw()
        return true
    end

    if sc == "forces" then
        for i = 1, #state.segments + 1 do
            if inButton(x, y, b["node_" .. i]) then startForceEdit("point", i) break end
        end
        if state.screen == "forces" then
            for i = 1, #state.segments do
                if inButton(x, y, b["fseg_" .. i]) then startForceEdit("dist", i) break end
            end
        end
        if state.screen == "forces" then
            if inButton(x, y, b.sup_left) then
                toggleSupport("left")
            elseif inButton(x, y, b.sup_right) then
                toggleSupport("right")
            elseif inButton(x, y, b.reset) then
                state.forces = {point = {}, distributed = {}}
                storage.saveAll(); builder.rebuildForces()
            elseif inButton(x, y, b.back) then
                state.screen = "main"
            end
        end
        ui.draw()
        return true
    end

    if sc == "force_edit" then
        local fe = state.fe
        if inButton(x, y, b.sign) then fe.neg = not fe.neg
        elseif inButton(x, y, b.del) then backspace(fe, "text")
        elseif inButton(x, y, b.zero) then
            if commitForce(true) then state.screen = "forces" end
        elseif inButton(x, y, b.ok) then
            if commitForce(false) then state.screen = "forces" end
        elseif inButton(x, y, b.cancel) then
            state.screen = "forces"
        else
            pressKeys(x, y, b, fe, "text")
        end
        ui.draw()
        return true
    end

    if sc == "files" then
        if inButton(x, y, b.save_as) then
            state.pendingFileName = ""
            state.screen = "file_name"
        elseif inButton(x, y, b.save_file) then
            if state.activeFile then
                local ok, err = storage.saveProject(state.activeFile)
                state.message = ok and "Project saved" or err
                state.messageReturn, state.screen = "files", "message"
            else
                state.pendingFileName = ""
                state.screen = "file_name"
            end
        elseif inButton(x, y, b.open_file) then
            state.fileList = storage.listProjects()
            state.filePage = 1
            state.screen = "open_file"
        elseif inButton(x, y, b.back) then state.screen = "main" end
        ui.draw()
        return true
    end

    if sc == "open_file" then
        local pages = math.max(1, math.ceil(#state.fileList / FILE_PAGE))
        if inButton(x, y, b.prev) then
            state.filePage = math.max(1, state.filePage - 1)
        elseif inButton(x, y, b.next) then
            state.filePage = math.min(pages, state.filePage + 1)
        elseif inButton(x, y, b.back) then
            state.screen = "files"
        else
            local first = (state.filePage - 1) * FILE_PAGE
            for i = 1, FILE_PAGE do
                local file = state.fileList[first + i]
                if file and inButton(x, y, b["file_" .. i]) then
                    if state.modified and (state.activeFile or #state.segments > 0) then
                        askConfirm({"Unsaved changes will be lost!", "Open '" .. file .. "' anyway?"},
                            function() doOpen(file) end, "open_file")
                    else
                        doOpen(file)
                    end
                    break
                end
            end
        end
        ui.draw()
        return true
    end

    if sc == "file_name" then
        for _, keysRow in ipairs(NAME_KEY_ROWS) do
            for _, key in ipairs(keysRow) do
                if inButton(x, y, b["name_key_" .. key]) then
                    if #state.pendingFileName < 32 then
                        state.pendingFileName = state.pendingFileName .. key
                    end
                    ui.draw()
                    return true
                end
            end
        end
        if inButton(x, y, b.name_backspace) then
            state.pendingFileName = state.pendingFileName:sub(1, -2)
        elseif inButton(x, y, b.name_save) then
            local name = state.pendingFileName
            local safe = storage.cleanName(name)
            if not safe then
                showMessage("Enter a file name", "file_name")
            elseif fs.exists(storage.projectPath(safe)) and safe ~= state.activeFile then
                askConfirm({"Project '" .. safe .. "' already exists.", "Overwrite it?"},
                    function() doSaveProject(name) end, "file_name")
            else
                doSaveProject(name)
            end
        elseif inButton(x, y, b.name_cancel) then
            state.screen = "files"
        end
        ui.draw()
        return true
    end

    if sc == "processor" then
        local pages = math.max(1, math.ceil(#state.procList / PROC_PAGE))
        if inButton(x, y, b.prev) then
            state.procPage = math.max(1, state.procPage - 1)
        elseif inButton(x, y, b.next) then
            state.procPage = math.min(pages, state.procPage + 1)
        elseif inButton(x, y, b.back) then
            state.screen = "main"
        elseif inButton(x, y, b.ping) then
            state.procResult = {ok = nil, lines = {"Checking connection ..."}}
            ui.draw()
            local ok, lines = storage.pingServer()
            state.procResult = {ok = ok, lines = lines}
        else
            for i = 1, PROC_PAGE do
                if inButton(x, y, b["pf_" .. i]) then
                    sendSelected(state.procList[(state.procPage - 1) * PROC_PAGE + i])
                    break
                end
            end
        end
        ui.draw()
        return true
    end

    if sc == "confirm" then
        local c = state.confirm
        if inButton(x, y, b.yes) then
            state.confirm = nil
            c.yes()
            if state.quit then return false end
        elseif inButton(x, y, b.no) then
            state.confirm = nil
            state.screen = c.back
        end
        ui.draw()
        return true
    end

    if sc == "confirm_clear" then
        if inButton(x, y, b.yes) then
            builder.clearAll()
            state.segments, state.nodes = {}, {}
            state.forces = {point = {}, distributed = {}}
            state.rebuildNodes()
            storage.saveAll()
            state.screen = "main"
        elseif inButton(x, y, b.no) then
            state.screen = "main"
        end
        ui.draw()
        return true
    end

    if sc == "message" and inButton(x, y, b.ok) then
        if state.messageReturn == "exit" then return false end
        state.screen = state.messageReturn or "main"
        state.messageReturn, state.message = nil, nil
        ui.draw()
    end
    return true
end

------------------------------------------------------------ MAIN
if not commands then
    error("Нужен Command Computer (API 'commands' недоступен)!")
end
monitor = peripheral.find("monitor")
if not monitor then error("No monitor found!") end

monitor.setTextScale(0.5)
W = monitor.getSize()
builder.onBusy = ui.drawBusy
if rednet then rednet.open(config.MODEM_SIDE) end

local loadErr = storage.loadAll()
if loadErr then
    state.message, state.messageReturn, state.screen = loadErr, "main", "message"
end
ui.draw()

local monName = peripheral.getName(monitor)
local running = true
while running do
    local event, p1, p2, p3 = os.pullEvent()

    if event == "monitor_touch" and p1 == monName then
        running = input.handleClick(p2, p3)
    elseif event == "monitor_resize" and p1 == monName then
        W = monitor.getSize()
        ui.draw()
    elseif event == "key" then
        running = input.handleKey(p1)
    elseif event == "char" then
        running = input.handleChar(p1)
    elseif event == "rednet_message" then
        local senderID, message, protocol = p1, p2, p3
        if protocol == config.SYNC_PROTOCOL and type(message) == "table"
           and message.event == "open_project" and message.project then
            -- 1. Принудительно сохраняем текущий проект (если открыт и изменён)
            commands.exec("weather clear")
            commands.exec("time set day")
            if state.modified and state.activeFile then
                local ok, err = storage.saveProject(state.activeFile)
                if not ok then
                    if rednet then
                        rednet.send(senderID, {event = "error", project = state.activeFile,
                            error = "Auto-save failed: " .. tostring(err)}, config.SYNC_PROTOCOL)
                    end
                end
            end
            -- 2. Загружаем запрошенный проект
            local ok, info = storage.loadProject(message.project)
            if ok then
                builder.rebuildAll()   -- построит и вызовет notifyBuilt
                if info then
                    state.message, state.messageReturn, state.screen = info, "main", "message"
                end
            else
                if rednet then
                    rednet.send(senderID, {event = "error", project = message.project,
                        error = info}, config.SYNC_PROTOCOL)
                end
            end
            ui.draw()
        end
    end
end

monitor.setBackgroundColor(COL.bg)
monitor.clear()
monitor.setCursorPos(1, 1)
monitor.write("Goodbye!")