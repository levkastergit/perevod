local _, addon = ...

local capitals = {}
local upper = "АБВГДЕЁЖЗИЙКЛМНОПРСТУФХЦЧШЩЪЫЬЭЮЯ"
local lower = "абвгдеёжзийклмнопрстуфхцчшщъыьэюя"
for i = 1, #upper, 2 do
    capitals[upper:sub(i, i + 1)] = lower:sub(i, i + 1)
end

local function key(text)
    text = text:gsub("[\208\209][\128-\191]", capitals):gsub("[A-Z]", string.lower):gsub("ё", "е")
    return (text:gsub("’", "'"):gsub("[ \t\r\n]+", " "):gsub("^ +", ""):gsub("[ !%.]+$", ""))
end

local dictionary = {RU = {}, EN = {}}
for _, row in ipairs(addon.phrases) do
    dictionary.RU[key(row[1])] = row[2]
    dictionary.EN[key(row[2])] = row[1]
    for _, alias in ipairs(row[3] or {}) do dictionary.RU[key(alias)] = row[2] end
    for _, alias in ipairs(row[4] or {}) do dictionary.EN[key(alias)] = row[1] end
end
addon.phrases = nil

local protected = {
    "^|c%x%x%x%x%x%x%x%x|H.-|h.-|h|r", "^|cn[%w_]+:|H.-|h.-|h|r", "^|H.-|h.-|h",
    "^|T.-|t", "^|A.-|a", "^|c%x%x%x%x%x%x%x%x", "^|cn[%w_]+:", "^|r", "^||", "^|",
    "^%[%[W%d+%]%]", "^{[%w\128-\255]+}",
}
function addon.mask(text)
    local parts, out, cursor = {}, {}, 1
    while true do
        local first = text:find("[|%[{]", cursor)
        if not first then break end
        out[#out + 1] = text:sub(cursor, first - 1)
        local part
        for _, pattern in ipairs(protected) do
            part = text:match(pattern, first)
            if part then break end
        end
        if part then
            parts[#parts + 1] = part
            out[#out + 1] = "[[W" .. #parts .. "]]"
            cursor = first + #part
        else
            out[#out + 1] = text:sub(first, first)
            cursor = first + 1
        end
    end
    out[#out + 1] = text:sub(cursor)
    return table.concat(out), parts
end

function addon.restore(text, parts)
    if text:find("[%z\1-\31\127|]") then return nil end
    local seen, invalid = {}, false
    local value = text:gsub("%[%[W(%d+)%]%]", function(id)
        id = tonumber(id)
        if not parts[id] or seen[id] then invalid = true; return "" end
        seen[id] = true
        return parts[id]
    end)
    for i = 1, #parts do if not seen[i] then return nil end end
    if not invalid then return value end
end

function addon.target(masked)
    local prose = masked:gsub("%[%[W%d+%]%]", " ")
    if prose:find("[\208\209][\128-\191]") then return "EN" end
    if prose:find("[A-Za-z]") then return "RU" end
end

local roles = {tank = "танк", healer = "хил", dps = "боец"}
local roleEn = {["танк"] = "tank", ["хил"] = "healer", ["лекарь"] = "healer", ["дд"] = "DPS", ["боец"] = "DPS"}
local places = {
    brd = {"BRD", "Глубины Чёрной горы"}, dm = {"DM", "DM"},
    sfk = {"SFK", "Крепость Тёмного Клыка"}, rfc = {"RFC", "Огненную пропасть"},
    rfk = {"RFK", "Лабиринты Иглошкурых"}, wc = {"WC", "Пещеры Стенаний"},
    zf = {"ZF", "Зул’Фаррак"}, ubrs = {"UBRS", "Верхнюю часть пика Чёрной горы"},
    lbrs = {"LBRS", "Нижнюю часть пика Чёрной горы"}, scholo = {"Scholo", "Некроситет"},
    strath = {"Strath", "Стратхольм"}, deadmines = {"The Deadmines", "Мёртвые копи"},
}
local aliases = {["брд"] = "brd", ["мк"] = "deadmines", ["зф"] = "zf", ["страт"] = "strath"}
for code, place in pairs(places) do aliases[key(place[2])] = code end

function addon.quick(masked, target)
    if not target then return nil end
    local source = key(masked)
    local result = dictionary[target][source]
    if result then return result end
    local n
    if target == "RU" then
        n = source:match("^pull in (%d+)$")
        if n then return "Пул через " .. n .. " сек." end
        local role, place = source:match("^lf1m (%a+) for (.+)$")
        if not role then role, place = source:match("^lf (%a+) for (.+)$") end
        if roles[role] and places[place] then
            return "В " .. places[place][2] .. " нужен " .. roles[role] .. "."
        end
    else
        n = source:match("^пул через (%d+) *сек[^ ]*$") or source:match("^пул через (%d+)$")
        if n then return "Pull in " .. n .. "." end
        local role, place = source:match("^нужен ([^ ]+) в (.+)$")
        local zone = places[aliases[place] or place]
        if roleEn[role] and zone then return "LF " .. roleEn[role] .. " for " .. zone[1] .. "." end
    end
end
