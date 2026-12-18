on isoDate(d)
	set y to year of d as integer
	set mo to month of d as integer
	set da to day of d as integer
	set hh to hours of d as integer
	set mi to minutes of d as integer
	set ss to seconds of d as integer
	return (y as string) & "-" & text -2 thru -1 of ("0" & (mo as string)) & "-" & text -2 thru -1 of ("0" & (da as string)) & "T" & text -2 thru -1 of ("0" & (hh as string)) & ":" & text -2 thru -1 of ("0" & (mi as string)) & ":" & text -2 thru -1 of ("0" & (ss as string))
end isoDate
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
	set d1 to my makeDate(item 1 of argv)
	set d2 to my makeDate(item 2 of argv)
	-- Optional arguments 3..n are the system calendar names to read.  The
	-- native app maps each schedule category to a calendar, so the Python
	-- tools pass the configured names here instead of relying on the three
	-- historical defaults.
	set calNames to {"课程与考试", "作业", "个人"}
	if (count of argv) > 2 then
		set calNames to {}
		repeat with i from 3 to (count of argv)
			set end of calNames to item i of argv
		end repeat
	end if
	set out to ""
	set us to ASCII character 31
	set rs to ASCII character 30
	tell application "Calendar"
		repeat with calName in calNames
			try
				tell calendar (calName as string)
					set evs to (every event whose start date ≥ d1 and start date ≤ d2)
					repeat with ev in evs
						set nm to ""
						try
							set nm to summary of ev
						end try
						set ds to ""
						try
							set ds to description of ev
						end try
						if ds is missing value then set ds to ""
						set loc to ""
						try
							set loc to location of ev
						end try
						if loc is missing value then set loc to ""
						set alarmText to ""
						try
							repeat with al in (display alarms of ev)
								set hasAbs to false
								try
									set td to trigger date of al
									if td is not missing value then
										set alarmText to alarmText & "abs:" & my isoDate(td) & ";"
										set hasAbs to true
									end if
								end try
								if hasAbs is false then
									try
										set ti to trigger interval of al
										if ti is not missing value then
											set alarmText to alarmText & "rel:" & (ti as string) & ";"
										end if
									end try
								end if
							end repeat
						end try
						set evurl to ""
						try
							set evurl to url of ev
						end try
						if evurl is missing value then set evurl to ""
						set out to out & (calName as string) & us & (uid of ev) & us & nm & us & my isoDate(start date of ev) & us & my isoDate(end date of ev) & us & ds & us & loc & us & alarmText & us & evurl & rs
					end repeat
				end tell
			end try
		end repeat
	end tell
	return out
end run
