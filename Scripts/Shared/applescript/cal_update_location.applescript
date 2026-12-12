on run argv
	set calName to item 1 of argv
	set theUid to item 2 of argv
	set loc to item 3 of argv
	set notes to item 4 of argv
	tell application "Calendar"
		tell calendar calName
			set ev to first event whose uid is theUid
			set location of ev to loc
			set description of ev to notes
			return uid of ev
		end tell
	end tell
end run
