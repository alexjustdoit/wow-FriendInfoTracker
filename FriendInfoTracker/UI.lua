local addon = FriendInfoTracker

local FRAME_WIDTH = 808
local FRAME_HEIGHT = 440
local ROW_WIDTH = 756
local LINE_HEIGHT = 14 -- one profession per line
local ROW_PADDING = 6
local HEADER_ROW_HEIGHT = 26
local RECIPE_PANEL_WIDTH = 300
local STALE_AFTER_SECONDS = 7 * 86400

-- Column layout shared by the column headers and every character row.
local COLUMNS = {
	{ key = "name", label = "Character", x = 6, width = 140 },
	{ key = "level", label = "Level", x = 168, width = 40, justify = "CENTER" },
	{ key = "zone", label = "Zone", x = 214, width = 150 },
	{ key = "primary", label = "Primary", x = 370, width = 150 },
	{ key = "secondary", label = "Secondary", x = 526, width = 150 },
	{ key = "updated", label = "Updated", x = 682, width = 54 },
}

-- The window is resizable; extra width beyond FRAME_WIDTH is shared between the
-- growing columns, so the base geometry is kept alongside the live values.
local MIN_WIDTH, MIN_HEIGHT = FRAME_WIDTH, 300
local MAX_WIDTH, MAX_HEIGHT = 1500, 1000
local rowWidth = ROW_WIDTH
for _, column in ipairs(COLUMNS) do
	column.baseX, column.baseWidth = column.x, column.width
	column.grow = column.key == "name" or column.key == "zone" or column.key == "primary" or column.key == "secondary"
end

local SETTINGS_ROW_HEIGHT = 50

local frame, recipePanel, settingsPanel
local selectedID
local hiddenExpanded = false -- the Hidden section starts collapsed each session

-- Friends are hidden by BattleTag (account-wide setting).
-- Characters are listed only if they're ours or their owner is currently one of
-- our Battle.net friends. Relayed records can belong to friends-of-friends or
-- carry no owner at all. The data is kept, just not shown.
local function IsListed(record, isMine)
	if isMine then
		return true
	end
	if not record.owner or record.owner == addon.GetMyBattleTag() then
		return false
	end
	local friendTags = FriendInfoTrackerSettings.friendTags
	return next(friendTags) == nil or friendTags[record.owner] == true
end

-- With "hide other faction" on, friends' characters on the opposing faction are
-- left out of the list. Records with no known faction stay visible.
local function IsOtherFaction(record, isMine)
	if isMine or not FriendInfoTrackerSettings.hideOtherFaction then
		return false
	end
	local mine = UnitFactionGroup("player")
	local faction = record.identity and record.identity.faction
	return mine ~= nil and faction ~= nil and faction ~= "" and faction ~= mine
end

local function IsFriendHidden(battleTag)
	return FriendInfoTrackerSettings.hiddenFriends[battleTag] == true
end

function addon.SetFriendName(battleTag, name)
	name = strtrim(name or "")
	FriendInfoTrackerSettings.friendNames[battleTag] = name ~= "" and name or nil
	addon.RefreshFrame()
	addon.RefreshSettings()
end

function addon.SetFriendHidden(battleTag, hidden)
	FriendInfoTrackerSettings.hiddenFriends[battleTag] = hidden and true or nil
	addon.RefreshFrame()
	addon.RefreshSettings()
end

---------------------------------------------------------------------------
-- Formatting helpers
---------------------------------------------------------------------------

local function RelativeTime(epoch)
	if not epoch then
		return "never"
	end
	local diff = time() - epoch
	if diff < 60 then
		return "just now"
	elseif diff < 3600 then
		return math.floor(diff / 60) .. "m ago"
	elseif diff < 86400 then
		return math.floor(diff / 3600) .. "h ago"
	else
		return math.floor(diff / 86400) .. "d ago"
	end
end
addon.RelativeTime = RelativeTime

-- Escapes UI markup in strings that may have come from other players.
local function Safe(text)
	return (tostring(text):gsub("|", "||"))
end

-- "Name#1234" -> "Name"
local function ShortTag(battleTag)
	return battleTag and battleTag:match("^([^#]+)") or "Unknown"
end

local function ClassColorString(text, classToken)
	local color = classToken and RAID_CLASS_COLORS and RAID_CLASS_COLORS[classToken]
	if not color then
		return text
	end
	return string.format("|c%s%s|r", color.colorStr, text)
end

local function Gray(text)
	return "|cff808080" .. text .. "|r"
end

-- "Name (Real Name)" when the user has entered a name for the friend.
local function FriendTitle(battleTag)
	local title = Safe(ShortTag(battleTag))
	local realName = FriendInfoTrackerSettings.friendNames[battleTag]
	return realName and (title .. " " .. Gray("(" .. Safe(realName) .. ")")) or title
end

local function LastUpdated(record)
	local latest
	for _, section in ipairs(addon.SECTIONS) do
		local updatedAt = record[section] and record[section].updatedAt
		if updatedAt and (not latest or updatedAt > latest) then
			latest = updatedAt
		end
	end
	return latest
end

-- Returns two lists of "Name rank" lines: primary and secondary.
local function ProfessionLines(record)
	local primary, secondary = {}, {}
	for _, prof in pairs(record.professions or {}) do
		if type(prof) == "table" and prof.name then
			local line = string.format("%s |cffffd100%d|r", Safe(prof.name), prof.rank or 0)
			table.insert(prof.type == "primary" and primary or secondary, line)
		end
	end
	table.sort(primary)
	table.sort(secondary)
	return primary, secondary
end

-- Profession name -> recipe list, skipping the section's metadata fields.
local function RecipeLists(record)
	local lists = {}
	for key, list in pairs(record.recipes or {}) do
		if type(list) == "table" and #list > 0 then
			lists[#lists + 1] = { profession = key, recipes = list }
		end
	end
	table.sort(lists, function(a, b)
		return a.profession < b.profession
	end)
	return lists
end

local function SourceText(record, section)
	local data = record[section]
	if not data then
		return nil
	end
	local how
	if data.source == "self" then
		how = "this account"
	elseif data.source == "bnet" then
		how = "friend list"
	elseif record.receivedFrom and record.receivedFrom == record.owner then
		how = "their addon"
	else
		how = "relayed via " .. Safe(ShortTag(record.receivedFrom))
	end
	return string.format("%s (%s)", RelativeTime(data.updatedAt), how)
end

---------------------------------------------------------------------------
-- Recipe fold-out panel
---------------------------------------------------------------------------

local RECIPE_LINE_HEIGHT = 14
local RECIPE_HEADER_HEIGHT = 20
local RECIPE_SCROLL_LINES = 3 -- lines moved per mouse-wheel step
local RECIPE_LINE_WIDTH = RECIPE_PANEL_WIDTH - 48

-- Professions start collapsed. While a search is active, matching
-- professions start expanded instead, and clicks collapse them for that
-- search only.
local expandedProfessions = {} -- [professionName] = true
local searchCollapsed = {} -- [professionName] = true, reset when the search changes
local searchText = ""

local RefreshRecipePanel

-- Scrolls a fixed number of lines per wheel step instead of the template's
-- default (half the visible height).
local function ScrollByLines(scrollFrame, delta)
	local step = RECIPE_LINE_HEIGHT * RECIPE_SCROLL_LINES
	local maxScroll = scrollFrame:GetVerticalScrollRange()
	local target = math.max(0, math.min(maxScroll, scrollFrame:GetVerticalScroll() - delta * step))
	if type(scrollFrame.ScrollBar) == "table" then
		scrollFrame.ScrollBar:SetValue(target) -- keeps the scrollbar thumb in sync
	else
		scrollFrame:SetVerticalScroll(target)
	end
end

local function CreateRecipePanel(parent)
	local panel = CreateFrame("Frame", "FriendInfoTrackerRecipes", parent, "BasicFrameTemplateWithInset")
	panel:SetWidth(RECIPE_PANEL_WIDTH)
	panel:SetPoint("TOPLEFT", parent, "TOPRIGHT", -2, 0)
	panel:SetPoint("BOTTOMLEFT", parent, "BOTTOMRIGHT", -2, 0)

	panel.title = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	panel.title:SetPoint("TOP", panel, "TOP", 0, -6)

	panel.subtitle = panel:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	panel.subtitle:SetPoint("TOPLEFT", panel, "TOPLEFT", 14, -30)
	panel.subtitle:SetPoint("RIGHT", panel, "RIGHT", -14, 0)
	panel.subtitle:SetJustifyH("LEFT")

	local search = CreateFrame("EditBox", "FriendInfoTrackerRecipeSearch", panel, "InputBoxTemplate")
	search:SetSize(RECIPE_PANEL_WIDTH - 40, 20)
	search:SetPoint("TOPLEFT", panel, "TOPLEFT", 22, -44)
	search:SetAutoFocus(false)
	search:SetMaxLetters(64)
	search.placeholder = search:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	search.placeholder:SetPoint("LEFT", search, "LEFT", 2, 0)
	search.placeholder:SetText("Search recipes")
	search:SetScript("OnTextChanged", function(self)
		local text = self:GetText() or ""
		self.placeholder:SetShown(text == "")
		local query = strtrim(text):lower()
		if query ~= searchText then
			searchText = query
			searchCollapsed = {}
			RefreshRecipePanel(true)
		end
	end)
	search:SetScript("OnEscapePressed", function(self)
		self:SetText("")
		self:ClearFocus()
	end)
	search:SetScript("OnEnterPressed", function(self)
		self:ClearFocus()
	end)
	panel.search = search

	local scrollFrame = CreateFrame("ScrollFrame", nil, panel, "UIPanelScrollFrameTemplate")
	scrollFrame:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, -72)
	scrollFrame:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -32, 10)
	scrollFrame:EnableMouseWheel(true)
	scrollFrame:SetScript("OnMouseWheel", ScrollByLines)

	local content = CreateFrame("Frame", nil, scrollFrame)
	content:SetSize(RECIPE_LINE_WIDTH, 1)
	scrollFrame:SetScrollChild(content)

	panel.message = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	panel.message:SetPoint("TOPLEFT", content, "TOPLEFT", 2, -2)
	panel.message:SetWidth(RECIPE_LINE_WIDTH - 4)
	panel.message:SetJustifyH("LEFT")
	panel.message:SetJustifyV("TOP")

	panel.content = content
	panel.scrollFrame = scrollFrame
	panel.lines = {}
	panel:SetScript("OnHide", function()
		selectedID = nil
		addon.RefreshFrame()
	end)
	panel:Hide()
	return panel
end

-- Pooled lines: profession headers (clickable, +/- icon) and recipe names.
local function GetRecipeLine(index)
	local line = recipePanel.lines[index]
	if line then
		return line
	end
	line = CreateFrame("Button", nil, recipePanel.content)
	line:SetWidth(RECIPE_LINE_WIDTH)

	line.hover = line:CreateTexture(nil, "HIGHLIGHT")
	line.hover:SetAllPoints()
	line.hover:SetColorTexture(1, 1, 1, 0.06)

	line.icon = line:CreateTexture(nil, "OVERLAY")
	line.icon:SetSize(14, 14)
	line.icon:SetPoint("LEFT", line, "LEFT", 0, 0)

	line.text = line:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	line.text:SetPoint("RIGHT", line, "RIGHT", -2, 0)
	line.text:SetJustifyH("LEFT")
	line.text:SetWordWrap(false)

	line:SetScript("OnClick", function(self)
		local profession = self.profession
		if not profession then
			return
		end
		if searchText ~= "" then
			searchCollapsed[profession] = not searchCollapsed[profession] or nil
		else
			expandedProfessions[profession] = not expandedProfessions[profession] or nil
		end
		RefreshRecipePanel()
	end)

	recipePanel.lines[index] = line
	return line
end

local function IsProfessionExpanded(profession)
	if searchText ~= "" then
		return not searchCollapsed[profession]
	end
	return expandedProfessions[profession] == true
end

-- resetScroll: jump back to the top (new character or new search). Data
-- refreshes keep the current scroll position.
RefreshRecipePanel = function(resetScroll)
	if not recipePanel or not recipePanel:IsShown() or not selectedID then
		return
	end
	local record = FriendInfoTrackerDB.characters[selectedID]
	if not record then
		recipePanel:Hide()
		return
	end
	if recipePanel.shownID ~= selectedID then
		recipePanel.shownID = selectedID
		resetScroll = true
	end
	local identity = record.identity or {}
	recipePanel.title:SetText(ClassColorString(Safe(identity.name or selectedID), identity.class) .. " - Recipes")
	recipePanel.subtitle:SetText(record.recipes and ("Updated " .. SourceText(record, "recipes")) or "")

	local lists = RecipeLists(record)
	local lineCount, offset = 0, 0
	local function AddLine(height, profession)
		lineCount = lineCount + 1
		local line = GetRecipeLine(lineCount)
		line:ClearAllPoints()
		line:SetPoint("TOPLEFT", recipePanel.content, "TOPLEFT", 0, -offset)
		line:SetHeight(height)
		line.profession = profession
		line:EnableMouse(profession ~= nil)
		line:Show()
		offset = offset + height
		return line
	end

	for _, entry in ipairs(lists) do
		local profession = entry.profession
		local professionMatches = searchText ~= "" and profession:lower():find(searchText, 1, true)
		local matches = {}
		for _, recipe in ipairs(entry.recipes) do
			if searchText == "" or professionMatches or recipe:lower():find(searchText, 1, true) then
				matches[#matches + 1] = recipe
			end
		end

		if #matches > 0 then
			local expanded = IsProfessionExpanded(profession)
			local count = searchText ~= "" and (#matches .. "/" .. #entry.recipes) or tostring(#entry.recipes)
			local header = AddLine(RECIPE_HEADER_HEIGHT, profession)
			header.icon:SetTexture(expanded and "Interface\\Buttons\\UI-MinusButton-Up" or "Interface\\Buttons\\UI-PlusButton-Up")
			header.icon:Show()
			header.text:SetFontObject("GameFontNormal")
			header.text:SetPoint("LEFT", header, "LEFT", 18, 0)
			header.text:SetText(Safe(profession) .. " " .. Gray("(" .. count .. ")"))
			if expanded then
				for _, recipe in ipairs(matches) do
					local line = AddLine(RECIPE_LINE_HEIGHT, nil)
					line.icon:Hide()
					line.text:SetFontObject("GameFontHighlightSmall")
					line.text:SetPoint("LEFT", line, "LEFT", 22, 0)
					line.text:SetText(Safe(recipe))
				end
			end
		end
	end

	for index = lineCount + 1, #recipePanel.lines do
		recipePanel.lines[index]:Hide()
	end

	local message
	if #lists == 0 then
		if record.level and record.level.source == "bnet" then
			message = "This friend isn't running FriendInfoTracker, so their recipes aren't available."
		else
			message = "No recipes recorded yet.\n\nRecipes are recorded when each profession window is opened on this character."
		end
	elseif lineCount == 0 then
		message = string.format("No recipes match \"%s\".", Safe(searchText))
	end
	recipePanel.message:SetShown(message ~= nil)
	recipePanel.message:SetText(message or "")
	if message then
		offset = math.max(offset, recipePanel.message:GetStringHeight() + 8)
	end

	recipePanel.content:SetHeight(math.max(1, offset))
	if resetScroll then
		recipePanel.scrollFrame:SetVerticalScroll(0)
	end
end

local function ToggleRecipePanel(id)
	if not recipePanel then
		recipePanel = CreateRecipePanel(frame)
	end
	if recipePanel:IsShown() and selectedID == id then
		recipePanel:Hide() -- OnHide clears the selection
		return
	end
	if settingsPanel then
		settingsPanel:Hide()
	end
	selectedID = id
	recipePanel:Show()
	RefreshRecipePanel(true)
	addon.RefreshFrame()
end

---------------------------------------------------------------------------
-- Main window
---------------------------------------------------------------------------

local function ShowRowTooltip(row)
	local entry = row.entry
	if entry and entry.kind == "hiddenHeader" then
		GameTooltip:SetOwner(row, "ANCHOR_CURSOR")
		GameTooltip:AddLine(hiddenExpanded and "Click to collapse" or "Click to expand", 1, 1, 1)
		GameTooltip:AddLine("Choose which friends are hidden in Settings.", 0.7, 0.7, 0.7, true)
		GameTooltip:Show()
		return
	end
	if not entry or entry.kind ~= "character" then
		return
	end
	local record = entry.record
	local identity = record.identity or {}

	GameTooltip:SetOwner(row, "ANCHOR_CURSOR")
	GameTooltip:AddLine(ClassColorString(Safe(identity.name or entry.id), identity.class))
	if record.owner then
		GameTooltip:AddLine(Safe(record.owner), 0.6, 0.6, 0.6)
	end
	if record.location and record.location.subzone and record.location.subzone ~= "" then
		GameTooltip:AddLine(Safe(record.location.subzone), 1, 1, 1)
	end

	GameTooltip:AddLine(" ")
	local sections = {
		{ "level", "Level" },
		{ "location", "Location" },
		{ "professions", "Professions" },
		{ "recipes", "Recipes" },
	}
	for _, section in ipairs(sections) do
		if section[1] == "level" and identity.class then
			local className = LOCALIZED_CLASS_NAMES_MALE and LOCALIZED_CLASS_NAMES_MALE[identity.class] or identity.class
			GameTooltip:AddDoubleLine("Class", ClassColorString(Safe(className), identity.class), 1, 0.82, 0, 0.7, 0.7, 0.7)
		end
		local text = SourceText(record, section[1])
		if text then
			GameTooltip:AddDoubleLine(section[2], text, 1, 0.82, 0, 0.7, 0.7, 0.7)
		end
	end
	GameTooltip:AddLine(" ")
	GameTooltip:AddLine("Click to show recipes", 0.5, 0.8, 1)
	GameTooltip:Show()
end

-- Repositions the column headers and every row's cells for the current width.
local function ApplyLayout(f)
	local share = math.max(0, f:GetWidth() - FRAME_WIDTH) / 4
	local shift = 0
	for _, column in ipairs(COLUMNS) do
		column.x = column.baseX + shift
		column.width = column.baseWidth + (column.grow and share or 0)
		if column.grow then
			shift = shift + share
		end
	end
	rowWidth = ROW_WIDTH + share * 4

	for _, column in ipairs(COLUMNS) do
		local label = f.headerLabels[column.key]
		label:SetPoint("TOPLEFT", f, "TOPLEFT", 12 + column.x, -34)
		label:SetWidth(column.width)
	end
	f.scrollChild:SetWidth(rowWidth)
	for _, row in ipairs(f.rows) do
		row:SetWidth(rowWidth)
		for _, column in ipairs(COLUMNS) do
			local cell = row.cells[column.key]
			cell:SetPoint("TOPLEFT", row, "TOPLEFT", column.x, -ROW_PADDING / 2)
			cell:SetWidth(column.width)
		end
		row.copy:SetPoint("TOPLEFT", row, "TOPLEFT", COLUMNS[1].x + COLUMNS[1].width + 2, -ROW_PADDING / 2)
	end
end

local function Clamp(value, low, high)
	return math.max(low, math.min(high, value))
end

-- Addons can't write to the clipboard, so show the name pre-selected in a
-- popup: Ctrl+C copies it, Esc closes.
StaticPopupDialogs["FRIENDINFOTRACKER_COPY_NAME"] = {
	text = "Press Ctrl+C to copy, then Esc.",
	button1 = CLOSE,
	hasEditBox = true,
	editBoxWidth = 260,
	timeout = 0,
	whileDead = true,
	hideOnEscape = true,
	preferredIndex = 3,
	OnShow = function(self, data)
		local editBox = self.editBox or self.EditBox
		editBox:SetText(data or "")
		editBox:HighlightText()
		editBox:SetFocus()
	end,
	EditBoxOnEnterPressed = function(self)
		self:GetParent():Hide()
	end,
	EditBoxOnEscapePressed = function(self)
		self:GetParent():Hide()
	end,
}

-- Just the character name, without the realm.
local function CharacterName(entry)
	local identity = entry.record.identity or {}
	return identity.name or entry.id:match("^(.+)%-[^%-]+%-%u%u$") or entry.id
end

local function CreateMainFrame()
	local f = CreateFrame("Frame", "FriendInfoTrackerFrame", UIParent, "BasicFrameTemplateWithInset")
	local saved = FriendInfoTrackerSettings.windowSize
	f:SetSize(
		saved and Clamp(saved.width or 0, MIN_WIDTH, MAX_WIDTH) or FRAME_WIDTH,
		saved and Clamp(saved.height or 0, MIN_HEIGHT, MAX_HEIGHT) or FRAME_HEIGHT)
	f:SetPoint("CENTER")
	f:SetMovable(true)
	f:SetResizable(true)
	if f.SetResizeBounds then
		f:SetResizeBounds(MIN_WIDTH, MIN_HEIGHT, MAX_WIDTH, MAX_HEIGHT)
	else
		f:SetMinResize(MIN_WIDTH, MIN_HEIGHT)
		f:SetMaxResize(MAX_WIDTH, MAX_HEIGHT)
	end
	f:EnableMouse(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", f.StartMoving)
	f:SetScript("OnDragStop", f.StopMovingOrSizing)
	f:SetClampedToScreen(true)
	tinsert(UISpecialFrames, "FriendInfoTrackerFrame") -- close with Escape

	f.title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	f.title:SetPoint("TOP", f, "TOP", 0, -6)
	f.title:SetText("FriendInfoTracker")

	-- Column headers
	f.headerLabels = {}
	for _, column in ipairs(COLUMNS) do
		local label = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
		label:SetPoint("TOPLEFT", f, "TOPLEFT", 12 + column.x, -34)
		label:SetWidth(column.width)
		label:SetJustifyH(column.justify or "LEFT")
		label:SetText(column.label)
		f.headerLabels[column.key] = label
	end
	local divider = f:CreateTexture(nil, "ARTWORK")
	divider:SetColorTexture(1, 0.82, 0, 0.25)
	divider:SetHeight(1)
	divider:SetPoint("TOPLEFT", f, "TOPLEFT", 14, -50)
	divider:SetPoint("TOPRIGHT", f, "TOPRIGHT", -34, -50)

	local scrollFrame = CreateFrame("ScrollFrame", nil, f, "UIPanelScrollFrameTemplate")
	scrollFrame:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -54)
	scrollFrame:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -32, 38)

	local scrollChild = CreateFrame("Frame", nil, scrollFrame)
	scrollChild:SetSize(rowWidth, 1)

	local settingsButton = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
	settingsButton:SetSize(90, 22)
	settingsButton:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 12, 10)
	settingsButton:SetText("Settings")
	settingsButton:SetScript("OnClick", function()
		addon.ToggleSettings()
	end)
	scrollFrame:SetScrollChild(scrollChild)

	f.scrollChild = scrollChild
	f.rows = {}

	-- Drag the bottom-right corner to resize; the size is remembered.
	local grip = CreateFrame("Button", nil, f)
	grip:SetSize(16, 16)
	grip:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -4, 4)
	grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
	grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
	grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
	grip:SetScript("OnMouseDown", function()
		f:StartSizing("BOTTOMRIGHT")
	end)
	grip:SetScript("OnMouseUp", function()
		f:StopMovingOrSizing()
		FriendInfoTrackerSettings.windowSize = { width = f:GetWidth(), height = f:GetHeight() }
		addon.RefreshFrame()
	end)
	f:SetScript("OnSizeChanged", function(self)
		ApplyLayout(self)
	end)
	ApplyLayout(f)

	-- Closing the main window also closes the fold-out panels, so they don't
	-- reappear with stale content next time.
	f:SetScript("OnHide", function()
		if recipePanel then
			recipePanel:Hide()
		end
		if settingsPanel then
			settingsPanel:Hide()
		end
	end)

	f:Hide()
	return f
end

local function CreateCell(row, column, template)
	local cell = row:CreateFontString(nil, "OVERLAY", template or "GameFontHighlightSmall")
	cell:SetPoint("TOPLEFT", row, "TOPLEFT", column.x, -ROW_PADDING / 2)
	cell:SetWidth(column.width)
	cell:SetJustifyH(column.justify or "LEFT")
	cell:SetJustifyV("TOP")
	cell:SetWordWrap(false)
	return cell
end

local function GetOrCreateRow(parent, index)
	local row = parent.rows[index]
	if row then
		return row
	end

	row = CreateFrame("Button", nil, parent.scrollChild)
	row:SetWidth(rowWidth)
	row:SetScript("OnEnter", ShowRowTooltip)
	row:SetScript("OnLeave", GameTooltip_Hide)
	row:SetScript("OnClick", function(self)
		local entry = self.entry
		if not entry then
			return
		end
		if entry.kind == "character" then
			ToggleRecipePanel(entry.id)
		elseif entry.kind == "hiddenHeader" then
			hiddenExpanded = not hiddenExpanded
			addon.RefreshFrame()
		end
	end)

	row.bg = row:CreateTexture(nil, "BACKGROUND")
	row.bg:SetAllPoints()

	row.hover = row:CreateTexture(nil, "HIGHLIGHT")
	row.hover:SetAllPoints()
	row.hover:SetColorTexture(1, 1, 1, 0.06)

	row.separator = row:CreateTexture(nil, "ARTWORK")
	row.separator:SetColorTexture(1, 1, 1, 0.05)
	row.separator:SetHeight(1)
	row.separator:SetPoint("BOTTOMLEFT")
	row.separator:SetPoint("BOTTOMRIGHT")

	row.header = row:CreateFontString(nil, "OVERLAY", "GameFontNormal")

	-- Plus/minus icon for the Hidden section header
	row.expand = row:CreateTexture(nil, "OVERLAY")
	row.expand:SetSize(14, 14)
	row.expand:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 4, 5)

	row.headerLine = row:CreateTexture(nil, "ARTWORK")
	row.headerLine:SetColorTexture(1, 0.82, 0, 0.35)
	row.headerLine:SetHeight(1)
	row.headerLine:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 2, 1)
	row.headerLine:SetPoint("BOTTOMRIGHT", row, "BOTTOMRIGHT", -2, 1)

	row.cells = {}
	for _, column in ipairs(COLUMNS) do
		local template = column.key == "name" and "GameFontNormal"
			or column.key == "updated" and "GameFontDisableSmall"
			or "GameFontHighlightSmall"
		row.cells[column.key] = CreateCell(row, column, template)
	end
	row.copy = CreateFrame("Button", nil, row)
	row.copy:SetSize(14, 14)
	row.copy:SetPoint("TOPLEFT", row, "TOPLEFT", COLUMNS[1].x + COLUMNS[1].width + 2, -ROW_PADDING / 2)
	row.copy:SetNormalTexture("Interface\\Icons\\INV_Misc_Note_01")
	row.copy:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
	row.copy:SetScript("OnClick", function(self)
		local entry = self:GetParent().entry
		if entry and entry.kind == "character" then
			StaticPopup_Show("FRIENDINFOTRACKER_COPY_NAME", nil, nil, CharacterName(entry))
		end
	end)
	row.copy:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
		GameTooltip:AddLine("Copy name")
		GameTooltip:AddLine("Copies the character name without the realm.", 0.7, 0.7, 0.7)
		GameTooltip:Show()
	end)
	row.copy:SetScript("OnLeave", GameTooltip_Hide)

	row.cells.primary:SetWordWrap(true)
	row.cells.secondary:SetWordWrap(true)
	row.cells.primary:SetSpacing(LINE_HEIGHT - 12)
	row.cells.secondary:SetSpacing(LINE_HEIGHT - 12)

	row.arrow = row:CreateTexture(nil, "OVERLAY")
	row.arrow:SetTexture("Interface\\ChatFrame\\ChatFrameExpandArrow")
	row.arrow:SetSize(12, 12)
	row.arrow:SetPoint("TOPRIGHT", row, "TOPRIGHT", -4, -ROW_PADDING / 2)

	parent.rows[index] = row
	return row
end

-- Flattens the DB into display entries. Visible groups come first (this
-- account, then friends alphabetically), each a header followed by its
-- characters sorted most-recently-updated first. Hidden friends go last,
-- under a collapsible "Hidden" header.
local function BuildEntries()
	local groups, order = {}, {}
	for id, record in pairs(FriendInfoTrackerDB.characters) do
		local isMine = record.isMine and true or false
		local key = isMine and "" or (record.owner or "?")
		if IsListed(record, isMine) and not IsOtherFaction(record, isMine) then
			if not groups[key] then
				groups[key] = { key = key, isMine = isMine, hidden = not isMine and IsFriendHidden(key), characters = {} }
				order[#order + 1] = groups[key]
			end
			table.insert(groups[key].characters, { kind = "character", id = id, record = record, updatedAt = LastUpdated(record) or 0 })
		end
	end

	table.sort(order, function(a, b)
		if a.isMine ~= b.isMine then
			return a.isMine
		end
		return ShortTag(a.key):lower() < ShortTag(b.key):lower()
	end)

	local entries, hiddenGroups = {}, {}
	local function AddGroup(group, dimmed)
		entries[#entries + 1] = {
			kind = "group",
			title = group.isMine and "Your characters" or FriendTitle(group.key),
			key = group.key,
			isMine = group.isMine,
			hidden = group.hidden,
			dimmed = dimmed,
		}
		table.sort(group.characters, function(a, b)
			return a.updatedAt > b.updatedAt
		end)
		for _, character in ipairs(group.characters) do
			character.dimmed = dimmed
			entries[#entries + 1] = character
		end
	end

	for _, group in ipairs(order) do
		if group.hidden then
			hiddenGroups[#hiddenGroups + 1] = group
		else
			AddGroup(group, false)
		end
	end
	if #hiddenGroups > 0 then
		entries[#entries + 1] = { kind = "hiddenHeader", count = #hiddenGroups }
		if hiddenExpanded then
			for _, group in ipairs(hiddenGroups) do
				AddGroup(group, true)
			end
		end
	end
	return entries
end

local FACTION_ICONS = {
	Alliance = "|TInterface\\TargetingFrame\\UI-PVP-Alliance:14:14:0:0:64:64:0:39:0:39|t ",
	Horde = "|TInterface\\TargetingFrame\\UI-PVP-Horde:14:14:0:0:64:64:0:39:0:39|t ",
}

local function ShowCharacterRow(row, entry, currentID)
	local record = entry.record
	local identity = record.identity or {}
	local primary, secondary = ProfessionLines(record)
	local lineCount = math.max(1, #primary, #secondary)
	row:SetHeight(lineCount * LINE_HEIGHT + ROW_PADDING)

	local cells = row.cells
	cells.name:SetText((FACTION_ICONS[identity.faction] or "") .. ClassColorString(Safe(identity.name or entry.id), identity.class))
	cells.level:SetText((record.level and record.level.value) or "-")
	cells.zone:SetText(Safe((record.location and record.location.zone) or "-"))
	cells.primary:SetText(#primary > 0 and table.concat(primary, "\n") or Gray("-"))
	cells.secondary:SetText(#secondary > 0 and table.concat(secondary, "\n") or Gray("-"))
	cells.updated:SetText(RelativeTime(entry.updatedAt > 0 and entry.updatedAt or nil))
	cells.primary:SetHeight(lineCount * LINE_HEIGHT)
	cells.secondary:SetHeight(lineCount * LINE_HEIGHT)

	if entry.id == selectedID then
		row.bg:SetColorTexture(0.2, 0.5, 1, 0.22)
		row.bg:Show()
	elseif entry.id == currentID then
		row.bg:SetColorTexture(1, 0.82, 0, 0.10)
		row.bg:Show()
	else
		row.bg:Hide()
	end

	row.copy:Show()
	row.arrow:SetShown(#RecipeLists(record) > 0)
	local isStale = entry.updatedAt > 0 and (time() - entry.updatedAt) > STALE_AFTER_SECONDS
	row:SetAlpha((isStale or entry.dimmed) and 0.5 or 1)
end

local function ShowHeaderRow(row, entry)
	row:SetHeight(HEADER_ROW_HEIGHT)
	row.bg:Hide()
	row.arrow:Hide()
	row.copy:Hide()
	row.header:ClearAllPoints()

	if entry.kind == "hiddenHeader" then
		row.expand:SetTexture(hiddenExpanded and "Interface\\Buttons\\UI-MinusButton-Up" or "Interface\\Buttons\\UI-PlusButton-Up")
		row.expand:Show()
		row.header:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 22, 4)
		row.header:SetText(string.format("Hidden %s", Gray("(" .. entry.count .. (entry.count == 1 and " friend)" or " friends)"))))
		row:SetAlpha(0.8)
		row:EnableMouse(true)
	else
		row.expand:Hide()
		row.header:SetPoint("BOTTOMLEFT", row, "BOTTOMLEFT", 4, 4)
		row.header:SetText(entry.title)
		row:SetAlpha(entry.dimmed and 0.6 or 1)
		row:EnableMouse(false)
	end
end

local function RefreshFrame()
	if not frame or not frame:IsShown() then
		return
	end

	local currentID = addon.GetCharacterID()
	local entries = BuildEntries()
	local offset = 0

	for index, entry in ipairs(entries) do
		local row = GetOrCreateRow(frame, index)
		row.entry = entry

		local isHeader = entry.kind ~= "character"
		row.header:SetShown(isHeader)
		row.headerLine:SetShown(isHeader)
		row.separator:SetShown(not isHeader)
		for _, cell in pairs(row.cells) do
			cell:SetShown(not isHeader)
		end

		if isHeader then
			ShowHeaderRow(row, entry)
		else
			row.expand:Hide()
			ShowCharacterRow(row, entry, currentID)
			row:EnableMouse(true)
		end

		row:ClearAllPoints()
		row:SetPoint("TOPLEFT", frame.scrollChild, "TOPLEFT", 0, -offset)
		offset = offset + row:GetHeight()
		row:Show()
	end

	for index = #entries + 1, #frame.rows do
		frame.rows[index].entry = nil
		frame.rows[index]:Hide()
	end

	frame.scrollChild:SetHeight(math.max(1, offset))
	RefreshRecipePanel()
	addon.RefreshSettings()
end
addon.RefreshFrame = RefreshFrame

---------------------------------------------------------------------------
-- Settings fold-out panel
---------------------------------------------------------------------------

local function CreateCheck(parent)
	local check = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
	check:SetSize(24, 24)
	check.label = check:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
	check.label:SetPoint("LEFT", check, "RIGHT", 2, 1)
	return check
end

local function CreateSectionHeader(parent, text, y)
	local header = parent:CreateFontString(nil, "OVERLAY", "GameFontNormal")
	header:SetPoint("TOPLEFT", parent, "TOPLEFT", 2, y)
	header:SetText(text)
	local line = parent:CreateTexture(nil, "ARTWORK")
	line:SetColorTexture(1, 0.82, 0, 0.35)
	line:SetHeight(1)
	line:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, y - 16)
	line:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, y - 16)
	return header
end

local FRIEND_LIST_TOP = -132

local function CreateSettingsPanel(parent)
	local panel = CreateFrame("Frame", "FriendInfoTrackerSettingsPanel", parent, "BasicFrameTemplateWithInset")
	panel:SetWidth(RECIPE_PANEL_WIDTH)
	panel:SetPoint("TOPLEFT", parent, "TOPRIGHT", -2, 0)
	panel:SetPoint("BOTTOMLEFT", parent, "BOTTOMRIGHT", -2, 0)

	panel.title = panel:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
	panel.title:SetPoint("TOP", panel, "TOP", 0, -6)
	panel.title:SetText("Settings")

	local scrollFrame = CreateFrame("ScrollFrame", nil, panel, "UIPanelScrollFrameTemplate")
	scrollFrame:SetPoint("TOPLEFT", panel, "TOPLEFT", 12, -32)
	scrollFrame:SetPoint("BOTTOMRIGHT", panel, "BOTTOMRIGHT", -32, 10)

	local content = CreateFrame("Frame", nil, scrollFrame)
	content:SetSize(RECIPE_PANEL_WIDTH - 48, 1)
	scrollFrame:SetScrollChild(content)
	panel.content = content

	-- General
	CreateSectionHeader(content, "General", -4)
	panel.minimapCheck = CreateCheck(content)
	panel.minimapCheck:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -26)
	panel.minimapCheck.label:SetText("Show minimap button")
	panel.minimapCheck:SetScript("OnClick", function(self)
		addon.SetMinimapButtonShown(self:GetChecked() and true or false)
	end)

	panel.factionCheck = CreateCheck(content)
	panel.factionCheck:SetPoint("TOPLEFT", content, "TOPLEFT", 0, -50)
	panel.factionCheck.label:SetText("Hide other faction's characters")
	panel.factionCheck:SetScript("OnClick", function(self)
		FriendInfoTrackerSettings.hideOtherFaction = self:GetChecked() and true or nil
		addon.RefreshFrame()
	end)

	-- Friends
	CreateSectionHeader(content, "Friends", -86)
	local hint = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	hint:SetPoint("TOPLEFT", content, "TOPLEFT", 2, -108)
	hint:SetWidth(RECIPE_PANEL_WIDTH - 52)
	hint:SetJustifyH("LEFT")
	hint:SetText("Unchecked friends move to the collapsed Hidden section. Use the box under each friend to set their real name.")

	panel.emptyText = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
	panel.emptyText:SetPoint("TOPLEFT", content, "TOPLEFT", 2, FRIEND_LIST_TOP - 4)
	panel.emptyText:SetText("No friends recorded yet.")

	panel.friendChecks = {}
	panel:Hide()
	return panel
end

-- Friends (by BattleTag) with cached characters, sorted by display name.
local function KnownFriends()
	local counts = {}
	for _, record in pairs(FriendInfoTrackerDB.characters) do
		local isMine = record.isMine
		if not isMine and IsListed(record, false) then
			local key = record.owner
			counts[key] = (counts[key] or 0) + 1
		end
	end
	local friends = {}
	for key, count in pairs(counts) do
		friends[#friends + 1] = { key = key, count = count }
	end
	table.sort(friends, function(a, b)
		return ShortTag(a.key):lower() < ShortTag(b.key):lower()
	end)
	return friends
end

function addon.RefreshSettings()
	if not settingsPanel or not settingsPanel:IsShown() then
		return
	end
	settingsPanel.minimapCheck:SetChecked(addon.IsMinimapButtonShown())
	settingsPanel.factionCheck:SetChecked(FriendInfoTrackerSettings.hideOtherFaction == true)

	local friends = KnownFriends()
	for index, friend in ipairs(friends) do
		local check = settingsPanel.friendChecks[index]
		if not check then
			check = CreateCheck(settingsPanel.content)
			check:SetPoint("TOPLEFT", settingsPanel.content, "TOPLEFT", 0, FRIEND_LIST_TOP - (index - 1) * SETTINGS_ROW_HEIGHT)
			check:SetScript("OnClick", function(self)
				addon.SetFriendHidden(self.friendKey, not self:GetChecked())
			end)
			settingsPanel.friendChecks[index] = check

			local edit = CreateFrame("EditBox", nil, settingsPanel.content, "InputBoxTemplate")
			edit:SetSize(RECIPE_PANEL_WIDTH - 90, 20)
			edit:SetPoint("TOPLEFT", check, "BOTTOMLEFT", 30, -2)
			edit:SetAutoFocus(false)
			edit:SetMaxLetters(40)
			edit:SetScript("OnEnterPressed", function(self)
				self:ClearFocus()
			end)
			edit:SetScript("OnEscapePressed", function(self)
				self:SetText(FriendInfoTrackerSettings.friendNames[self.friendKey] or "")
				self:ClearFocus()
			end)
			edit:SetScript("OnEditFocusLost", function(self)
				if self.friendKey and strtrim(self:GetText()) ~= (FriendInfoTrackerSettings.friendNames[self.friendKey] or "") then
					addon.SetFriendName(self.friendKey, self:GetText())
				end
			end)
			check.edit = edit
		end
		check.friendKey = friend.key
		check.edit.friendKey = friend.key
		if not check.edit:HasFocus() then
			check.edit:SetText(FriendInfoTrackerSettings.friendNames[friend.key] or "")
		end
		check.edit:Show()
		check.label:SetText(Safe(ShortTag(friend.key)) .. " " .. Gray("(" .. friend.count .. (friend.count == 1 and " character)" or " characters)")))
		check:SetChecked(not IsFriendHidden(friend.key))
		check:Show()
	end
	for index = #friends + 1, #settingsPanel.friendChecks do
		settingsPanel.friendChecks[index]:Hide()
		settingsPanel.friendChecks[index].edit:Hide()
	end
	settingsPanel.emptyText:SetShown(#friends == 0)
	settingsPanel.content:SetHeight(-FRIEND_LIST_TOP + math.max(1, #friends) * SETTINGS_ROW_HEIGHT + 8)
end

local function ToggleUI()
	if not frame then
		frame = CreateMainFrame()
	end
	if frame:IsShown() then
		frame:Hide()
	else
		frame:Show()
		RefreshFrame()
	end
end
addon.ToggleUI = ToggleUI

function addon.ToggleSettings()
	if not frame then
		frame = CreateMainFrame()
	end
	if not frame:IsShown() then
		frame:Show()
		RefreshFrame()
	end
	if not settingsPanel then
		settingsPanel = CreateSettingsPanel(frame)
	end
	if settingsPanel:IsShown() then
		settingsPanel:Hide()
		return
	end
	if recipePanel then
		recipePanel:Hide()
	end
	settingsPanel:Show()
	addon.RefreshSettings()
end

-- Prints every stored record whose id matches, to debug duplicate or odd rows.
local function DumpCharacters(query)
	query = strtrim(query or ""):lower()
	if query == "" then
		print("|cff33ff99FriendInfoTracker:|r usage: /fit dump <character name>")
		return
	end
	local found = 0
	for id, record in pairs(FriendInfoTrackerDB.characters) do
		local identity = record.identity
		if id:lower():find(query, 1, true) or (identity and identity.name and identity.name:lower():find(query, 1, true)) then
			found = found + 1
			print(string.format("|cff33ff99%s|r  owner=%s  receivedFrom=%s%s", id, tostring(record.owner),
				tostring(record.receivedFrom), record.isMine and "  (mine)" or ""))
			print(string.format("    identity: %s", identity and string.format("name=%s realm=%s region=%s class=%s race=%s faction=%s guid=%s",
				tostring(identity.name), tostring(identity.realm), tostring(identity.region), tostring(identity.class),
				tostring(identity.race), tostring(identity.faction), tostring(identity.guid)) or "none"))
			for _, section in ipairs(addon.SECTIONS) do
				local data = record[section]
				if data then
					print(string.format("    %s: %s (%s)", section, RelativeTime(data.updatedAt), tostring(data.source)))
				end
			end
		end
	end
	if found == 0 then
		print("|cff33ff99FriendInfoTracker:|r no records match '" .. query .. "'")
	end
end

local function PrintHelp()
	print("|cff33ff99FriendInfoTracker:|r commands")
	print("  /fit - toggle the window")
	print("  /fit sync - re-sync with online friends now")
	print("  /fit status - friends running the addon and when each last synced")
	print("  /fit dump <name> - show stored records for a character")
	print("  /fit whoami - show how the game reports your character's name")
	print("  /fit bnet - show how the friend list reports online friends")
	print("  /fit settings - open the settings panel")
	print("  /fit minimap - show/hide the minimap button")
end

SLASH_FRIENDINFOTRACKER1 = "/fit"
SLASH_FRIENDINFOTRACKER2 = "/friendinfotracker"
SlashCmdList["FRIENDINFOTRACKER"] = function(input)
	local text = strtrim(input or "")
	local command, argument = text:match("^(%S*)%s*(.-)$")
	command = command:lower()
	if command == "" then
		ToggleUI()
	elseif command == "sync" then
		addon.ForceSync()
	elseif command == "status" then
		addon.PrintStatus()
	elseif command == "dump" then
		DumpCharacters(argument)
	elseif command == "whoami" then
		local fullName, fullRealm = UnitFullName("player")
		print("|cff33ff99FriendInfoTracker:|r name APIs for your character")
		print(string.format("  UnitName=%q  UnitFullName=%q,%q  GetUnitName=%q", tostring(UnitName("player")), tostring(fullName), tostring(fullRealm), tostring(GetUnitName("player", true))))
		print(string.format("  stored id=%q", tostring(addon.GetCharacterID())))
	elseif command == "bnet" then
		addon.PrintBattleNetFriends()
	elseif command == "settings" then
		addon.ToggleSettings()
	elseif command == "minimap" then
		addon.ToggleMinimapButton()
	else
		PrintHelp()
	end
end
