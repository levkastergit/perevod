local _, addon = ...
local chat = ChatFrameUtil
local panel = CreateFrame("Frame", nil, UIParent, "BackdropTemplate")
panel:SetSize(428, 234)
panel:SetFrameStrata("DIALOG")
panel:SetClampedToScreen(true)
panel:EnableMouse(true)
panel:SetBackdrop({bgFile = "Interface\\Buttons\\WHITE8X8", edgeFile = "Interface\\Buttons\\WHITE8X8", edgeSize = 1})
panel:SetBackdropColor(0.055, 0.075, 0.10, 0.97)
panel:SetBackdropBorderColor(0.27, 0.41, 0.47)
panel:SetMovable(true)
panel:RegisterForDrag("LeftButton")
panel:SetScript("OnDragStart", panel.StartMoving)
panel:SetScript("OnDragStop", panel.StopMovingOrSizing)
panel:Hide()

local function label(font, x, y, value)
    local region = panel:CreateFontString(nil, "OVERLAY", font)
    region:SetPoint("TOPLEFT", x, y)
    region:SetJustifyH("LEFT")
    region:SetText(value)
    return region
end
local function button(parent, caption, width, height)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(width, height)
    b:SetText(caption)
    return b
end
local function field(y)
    local box = CreateFrame("EditBox", nil, panel, "InputBoxTemplate")
    box:SetPoint("TOPLEFT", 20, y)
    box:SetSize(388, 26)
    box:SetAutoFocus(false)
    box:SetScript("OnEscapePressed", function() panel:Hide() end)
    return box
end
label("GameFontNormalLarge", 16, -14, "Переводчик")
local direction = button(panel, "Авто", 98, 22)
direction:SetPoint("TOPRIGHT", -40, -10)
local close = CreateFrame("Button", nil, panel, "UIPanelCloseButton")
close:SetPoint("TOPRIGHT", 0, 0)
close:SetScript("OnClick", function() panel:Hide() end)
label("GameFontHighlightSmall", 16, -47, "Исходное сообщение")
local source = field(-60)
local outputLabel = label("GameFontHighlightSmall", 16, -96, "Перевод")
local output = field(-109)
local hint = label("GameFontHighlightSmall", 16, -147, "")
hint:SetWidth(396)
local translate = button(panel, "Перевести", 114, 25)
translate:SetPoint("BOTTOMLEFT", 14, 14)
local apply = button(panel, "Вставить в чат", 154, 25)
apply:SetPoint("BOTTOMRIGHT", -14, 14)

local pending, incoming, origin, originFrame, resumeDraft, hasResult
local selected, serial, busy = 1, 0, false
local modes = {"Авто", "EN → RU", "RU → EN"}
local cache, cacheOrder, cachePos = {}, {}, 0
local function remember(id, value)
    if not cache[id] then
        cachePos = cachePos % 200 + 1
        if cacheOrder[cachePos] then cache[cacheOrder[cachePos]] = nil end
        cacheOrder[cachePos] = id
    end
    cache[id] = value
end
local function cacheKey(text, lang) return lang .. ":" .. text end

local function setOutput(value)
    busy = true
    output:SetText(value or "")
    output:SetCursorPosition(0)
    busy = false
end
local function resetResult()
    pending = nil
    hasResult = false
    setOutput("")
    outputLabel:SetText("Перевод")
    apply:Disable()
    hint:SetText("")
end
local function showResult(value, lang)
    pending = nil
    hasResult = true
    setOutput(value)
    output:SetFocus()
    outputLabel:SetText(lang == "RU" and "Перевод на русский" or "Перевод на английский")
    hint:SetText(incoming and "Перевод можно вывести в своё окно чата." or "Можно поправить перевод перед вставкой в чат.")
    apply:Enable()
end
local function showError(text)
    resetResult()
    hint:SetText(text)
end

local function run()
    resetResult()
    local text = source:GetText():match("^ *(.-) *$")
    if text == "" then source:SetFocus(); return end
    if text:sub(1, 1) == "/" then showError("Введите текст сообщения без команды канала."); return end
    local masked, parts = addon.mask(text)
    local lang = selected == 2 and "RU" or selected == 3 and "EN" or addon.target(masked)
    if not lang then showError("Выберите направление перевода вверху."); return end
    local id = cacheKey(text, lang)
    local known = cache[id] or addon.quick(masked, lang)
    if known then showResult(known, lang); return end
    serial = serial + 1
    local token = time() .. "-" .. serial
    pending = {token = token, lang = lang, parts = parts, id = id, request = "WFT1:" .. token .. ":" .. lang .. ":" .. masked}
    outputLabel:SetText("Обмен с помощником Windows")
    setOutput(pending.request)
    output:SetFocus()
    output:HighlightText()
    hint:SetText("Запустите помощник. Здесь нажмите Ctrl+C, дождитесь звукового сигнала и нажмите Ctrl+V.")
end
translate:SetScript("OnClick", run)
source:SetScript("OnEnterPressed", run)
source:SetScript("OnTextChanged", function(_, typed) if typed then resetResult() end end)
direction:SetScript("OnClick", function()
    selected = selected % #modes + 1
    direction:SetText(modes[selected])
    run()
end)
output:SetScript("OnTextChanged", function(self, typed)
    if not typed or busy then return end
    if not pending then
        if hasResult and self:GetText() ~= "" then apply:Enable() else apply:Disable() end
        return
    end
    local value = self:GetText()
    local state, token, body = value:match("^WFT1%-(%u+):(%d+%-%d+):(.+)$")
    if token == pending.token and state == "OK" then
        local full = addon.restore(body, pending.parts)
        if full and full:find("[^ ]") then
            remember(pending.id, full)
            showResult(full, pending.lang)
            return
        end
        showError("Ответ повредил игровую ссылку. Попробуйте переформулировать сообщение.")
    elseif token == pending.token and state == "ERR" then
        showError(body:gsub("|", ""))
    else
        setOutput(pending.request)
        self:HighlightText()
        hint:SetText("Ответ ещё не получен. Проверьте помощник и снова нажмите Ctrl+V. Чтобы повторить запрос, нажмите Ctrl+C.")
    end
end)

local function restoreDraft(saved, value)
    local box = saved.box
    box:SetChatType(saved.channel)
    box:SetAttribute("tellTarget", saved.recipient)
    box:SetAttribute("channelTarget", saved.number)
    chat.ActivateChat(box)
    box:SetText(value)
    box:SetCursorPosition(#value)
    box:UpdateHeader()
end
local function open(text, reader, frame)
    incoming, originFrame = reader, frame
    origin = nil
    selected = 1
    direction:SetText(modes[1])
    local active = chat.GetActiveWindow()
    local box = active or chat.ChooseBoxForSend(SELECTED_CHAT_FRAME or DEFAULT_CHAT_FRAME)
    if box then
        origin = {box = box, draft = box:GetText(), channel = box:GetChatType(),
            recipient = box:GetAttribute("tellTarget"), number = box:GetAttribute("channelTarget")}
        if active and origin.draft ~= "" and origin.draft:sub(1, 1) ~= "/" then resumeDraft = origin end
        if not reader and text == "" and active then text = origin.draft end
    end
    apply:SetText(reader and "Показать в чате" or "Вставить в чат")
    panel:Show()
    source:SetText(text)
    resetResult()
    if text ~= "" then run() else source:SetFocus() end
end
apply:SetScript("OnClick", function()
    if pending then return end
    local value = output:GetText():match("^ *(.-) *$")
    if value == "" then return end
    if incoming then
        (originFrame or DEFAULT_CHAT_FRAME):AddMessage("|cff80d5c3[Переводчик]|r " .. value)
        panel:Hide()
        return
    end
    if value:sub(1, 1) == "/" or value:find("[%z\1-\31\127]") then
        hint:SetText("Для отправки нужен текст сообщения в одну строку."); return
    end
    local box = origin and origin.box or chat.ChooseBoxForSend(DEFAULT_CHAT_FRAME)
    local maxBytes = box:GetMaxBytes()
    if #value > (maxBytes > 0 and math.min(255, maxBytes) or 255) then
        hint:SetText("Перевод длиннее лимита чата. Сократите его в поле перевода."); return
    end
    if origin and box:GetText() ~= "" and box:GetText() ~= origin.draft then
        hint:SetText("В чате уже другой черновик. Скопируйте перевод или освободите строку чата."); return
    end
    resumeDraft = nil
    panel:Hide()
    if origin then restoreDraft(origin, value) else chat.OpenChat(value) end
end)
panel:SetScript("OnHide", function()
    pending = nil
    source:ClearFocus()
    output:ClearFocus()
    if resumeDraft and (resumeDraft.box:GetText() == "" or resumeDraft.box:GetText() == resumeDraft.draft) then
        restoreDraft(resumeDraft, resumeDraft.draft)
    end
    resumeDraft = nil
end)

local recent, nextId = {}, 0
local function filter(frame, event, msg, ...)
    if issecretvalue and issecretvalue(msg) then return false end
    if type(msg) ~= "string" or #msg > 4096 then return false end
    local masked = addon.mask(msg)
    local lang = addon.target(masked)
    if not lang then return false end
    local value = cache[cacheKey(msg, lang)] or addon.quick(masked, lang)
    if value then
        return false, msg .. "  |cff80d5c3→ " .. value .. "|r", ...
    end
    nextId = nextId + 1
    recent[nextId - 600] = nil
    recent[nextId] = msg
    return false, msg .. "  |cff80d5c3|Hwftranslate:" .. nextId .. "|h[" .. lang .. "]|h|r", ...
end
LinkUtil.RegisterLinkHandler("wftranslate", function(link, _, _, context)
    local id = tonumber(link:match("^wftranslate:(%d+)$"))
    local frame = context and context.frame or DEFAULT_CHAT_FRAME
    if recent[id] then open(recent[id], true, frame)
    else frame:AddMessage("Переводчик: сообщение устарело.") end
end)
for _, channel in ipairs({"SAY", "YELL", "WHISPER", "PARTY", "PARTY_LEADER", "RAID", "RAID_LEADER",
    "RAID_WARNING", "GUILD", "OFFICER", "CHANNEL", "INSTANCE_CHAT", "INSTANCE_CHAT_LEADER", "BN_WHISPER"}) do
    chat.AddMessageEventFilter("CHAT_MSG_" .. channel, filter)
end
local toggle = button(UIParent, "RU / EN", 62, 20)
toggle:SetPoint("BOTTOMRIGHT", ChatFrame1, "TOPRIGHT", 0, 5)
toggle:SetScript("OnClick", function()
    if panel:IsShown() then panel:Hide() else open("", false) end
end)
panel:SetPoint("BOTTOMLEFT", ChatFrame1, "TOPLEFT", 0, 30)
SLASH_WOWFOREVERTRANSLATE1 = "/tr"
SLASH_WOWFOREVERTRANSLATE2 = "/перевод"
SlashCmdList.WOWFOREVERTRANSLATE = function(text) open(text or "", false) end
