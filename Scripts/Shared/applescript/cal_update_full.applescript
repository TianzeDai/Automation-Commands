on makeDate(s)
	set oldDelims to AppleScript's text item delimiters
	set AppleScript's text item delimiters to {"-", " ", ":", "T"}
	set p to text items of s
	set AppleScript's text item delimiters to oldDelims
	set d to current date
	set day of d to 1
	set year of d to item 1 of p as integer
	set month of d to item 2 of p as integer
	set day of d to item 3 of p as integer
	set hours of d to item 4 of p as integer
	set minutes of d to item 5 of p as integer
	set seconds of d to 0
	return d
end makeDate
on run argv
	set calName to item 1 of argv
	set theUid to item 2 of argv
	set summ to item 3 of argv
	set sd to my makeDate(item 4 of argv)
	set ed to my makeDate(item 5 of argv)
	set notes to item 6 of argv
	set loc to ""
	if (count of argv) ≥ 10 then set loc to item 10 of argv
	set trigs to {}
	if (count of argv) ≥ 9 then set trigs to {item 7 of argv, item 8 of argv, item 9 of argv}
	tell application "Calendar"
		tell calendar calName
			set ev to first event whose uid is theUid
			-- 完结标记：已经改成“✅ 已完成”的标题，不能被日程提取或编辑改回“⏰ 截止”。
			set oldSummary to summary of ev
			if (oldSummary starts with "✅ 已完成") and (summ starts with "⏰ 截止") then
				set prefixLength to count of characters of "⏰ 截止"
				set summ to "✅ 已完成" & (text (prefixLength + 1) thru -1 of summ)
			end if
			set summary of ev to summ
			set end date of ev to ed
			set start date of ev to sd
			set location of ev to loc
			set description of ev to notes
			-- Only replace alarms when the caller actually passed new ones;
			-- editing title/time/location must not erase the existing reminders.
			set hasNewAlarms to false
			if (count of argv) ≥ 9 then
				if (item 7 of argv is not "") or (item 8 of argv is not "") or (item 9 of argv is not "") then
					set hasNewAlarms to true
				end if
			end if
			if hasNewAlarms then
				repeat with al in (display alarms of ev)
					delete al
				end repeat
				repeat with i from 7 to 9
					if item i of argv is not "" then
						make new display alarm at end of display alarms of ev with properties {trigger date:my makeDate(item i of argv)}
					end if
				end repeat
			end if
			return uid of ev
		end tell
	end tell
end run
