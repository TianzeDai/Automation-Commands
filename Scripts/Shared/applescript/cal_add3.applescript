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
	set summ to item 2 of argv
	set sd to my makeDate(item 3 of argv)
	set ed to my makeDate(item 4 of argv)
	set loc to item 5 of argv
	set notes to item 6 of argv
	tell application "Calendar"
		tell calendar calName
			set ev to make new event at end of events with properties {summary:summ, start date:sd, end date:ed, allday event:false, location:loc, description:notes}
			repeat with i from 7 to 9
				if item i of argv is not "" then
					make new display alarm at end of display alarms of ev with properties {trigger date:my makeDate(item i of argv)}
				end if
			end repeat
			if (count of argv) ≥ 10 then
				if item 10 of argv is not "" then set url of ev to item 10 of argv
			end if
			return uid of ev
		end tell
	end tell
end run
