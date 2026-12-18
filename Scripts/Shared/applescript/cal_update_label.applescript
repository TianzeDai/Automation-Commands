on run argv
	set calName to item 1 of argv
	set theUid to item 2 of argv
	set newSummary to item 3 of argv
	set newNotes to item 4 of argv
	tell application "Calendar"
		tell calendar calName
			set ev to first event whose uid is theUid
			set summary of ev to newSummary
			set description of ev to newNotes
			if (count of argv) ≥ 5 then
				if item 5 of argv is not "" then set url of ev to item 5 of argv
			end if
			return uid of ev
		end tell
	end tell
end run
