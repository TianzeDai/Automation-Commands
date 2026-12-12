
-- 自动化指令（后台引擎）
-- 负责控制 Safari；界面由原生 SwiftUI 外壳显示。
-- 不代答、不代交作业和测试；讨论只处理教师参与主题，且由用户主动启动。

property appTitle : "自动化指令"
-- 课程 URL 由界面按用户选择实时传入；引擎不再内置任何课程。
property yuketangCoursePrefix : ""
property yuketangVideoPrefix : ""
property moocPrefix : ""
property pollSeconds : 2

property sessionActive : false
property paused : false
property site : ""
property videoOn : true
property docOn : true
property quizOn : false
property speedText : "1.5"

property controllerJS : ""
property yuketangJSBase64 : "__YUKETANG_JS_BASE64__"
property moocJSBase64 : "__MOOC_JS_BASE64__"

property caffeinatePid : ""
property lastState : ""
property noTargetTicks : 0
property errorTicks : 0
property fatalTicks : 0
property stuckTicks : 0
property findError : ""
property findErrorNum : 0
property logFilePath : ""
property bridgePid : ""
property commandFilePath : ""
property statusFilePath : ""
property bridgePort : 48765
property detailJS : "(()=>{const v=document.querySelector('video');const y=document.querySelector('.leaf-item.is-active .leaf-item-title');const m=document.querySelector('button[role=tab][aria-selected=true]');const d=document.querySelector('.mooc-docs-reader__page-status');const u=document.querySelector('.learning-space-control-unit');const cm=u?((u.innerText||'').match(/完成度[：:][^0-9]*([0-9]+(?:[.][0-9]+)?)/)):null;const b=document.body.innerText||'';let course=null;const pm=b.match(/(?:学习|课程|总)进度[^0-9]*([0-9]+)[^0-9]*([0-9]+)/);if(pm){const done=Number(pm[1]),total=Number(pm[2]);course={done,total,percent:total?Math.round(done*1000/total)/10:0,explicit:true}}if(!course){const its=[...document.querySelectorAll('.leaf-item')];if(its.length){const done=its.filter(e=>e.querySelector('.icon-yuanquangou-mianzhuang')).length;course={done,total:its.length,percent:Math.round(done*1000/its.length)/10,explicit:false}}}if(!course){const ds=[...document.querySelectorAll('.chapter-list .leaf-detail')];if(ds.length){const done=ds.filter(e=>/已完成|100%/.test(e.innerText||'')).length;course={done,total:ds.length,percent:Math.round(done*1000/ds.length)/10,explicit:false}}}if(!course&&location.hostname.indexOf('icourse163')>=0){try{const c=JSON.parse(sessionStorage.getItem('al_mooc_course')||'null');if(c&&c.total)course={done:c.done,total:c.total,percent:c.percent,explicit:c.explicit===true}}catch(e){}}return JSON.stringify({title:(y&&y.innerText.trim())||(m&&m.getAttribute('aria-label'))||'',video:(v&&isFinite(v.duration)&&v.duration>0)?{time:v.currentTime,duration:v.duration,paused:v.paused}:null,doc:d?d.innerText.trim():null,completion:cm?Number(cm[1]):null,course})})()"

on run
  set sessionActive to false
  set stuckTicks to 0
  set logFilePath to ""
  set findError to ""
  set findErrorNum to 0
  my resetLog()
  my writeLog("应用启动")

  my startBridge()
  my writeStatus("idle", "{}")
end run

on reopen
  -- 后台引擎没有窗口。
end reopen

on open location theURL
  set u to theURL as text
  my writeLog("收到 URL: " & u)

  if u contains "://stop" then
    my stopSession("自动化指令已停止。", true)
    return
  end if

  if u contains "://start?" then
    set q to text ((offset of "?" in u) + 1) thru -1 of u
    set newSite to my queryValue(q, "site")
    set videoText to my queryValue(q, "video")
    set docText to my queryValue(q, "doc")
    set quizText to my queryValue(q, "quiz")
    set sp to my queryValue(q, "speed")
    set courseText to my queryValue(q, "course")

    if newSite is not "yuketang" and newSite is not "mooc" then
      my writeLog("未知站点: " & newSite)
      return
    end if
    if sp is not "1" and sp is not "1.25" and sp is not "1.5" and sp is not "1.75" and sp is not "2" then
      set sp to "1.5"
    end if

    set wantVideo to (videoText is "1")
    set wantDoc to (docText is "1")
    set wantQuiz to (quizText is "1")
    my startSession(newSite, wantVideo, wantDoc, wantQuiz, sp, courseText)
  end if
end open location

on idle
  my processBridgeCommand()
  if not sessionActive then return 2

  set targetTab to my findSiteTab()
  if targetTab is missing value then
    if my isSafariLoginPage() then
      set noTargetTicks to 0
      my writeStatus("login-required", "{\"title\":\"等待登录\"}")
      return pollSeconds
    end if
    if findError is not "" and my isFatalSafariError(findError, findErrorNum) then
      set hintText to my permissionHint(findError, findErrorNum)
      my stopSession(hintText, false)
      try
        display dialog hintText with title appTitle buttons {"好"} default button "好" with icon stop
      end try
      return 2
    end if
    my writeStatus("waiting-target", "{}")
    set noTargetTicks to noTargetTicks + 1
    if noTargetTicks is 1 then my writeLog("正在等待课程标签页…")
    if noTargetTicks is greater than or equal to 30 then
      my stopSession("没有找到课程页面，自动化指令已停止。", true)
    end if
    return pollSeconds
  end if

  set noTargetTicks to 0

  set configJS to "window.__AL_CONFIG={site:'" & site & "',video:" & my boolText(videoOn) & ",doc:" & my boolText(docOn) & ",quiz:" & my boolText(quizOn) & ",paused:" & my boolText(paused) & ",speed:" & speedText & "};"
  set fullJS to configJS & controllerJS

  try
    with timeout of 15 seconds
      tell application "Safari"
        set res to do JavaScript fullJS in targetTab
      end tell
    end timeout

    set errorTicks to 0
    set fatalTicks to 0
    if res is missing value then set res to "waiting"
    set res to res as text

    set detailText to "{}"
    try
      with timeout of 5 seconds
        tell application "Safari"
          set detailText to do JavaScript detailJS in targetTab
        end tell
      end timeout
    end try
    my writeStatus(res, detailText)

    if res is not lastState then
      set lastState to res
      if res is not "video-playing" and res is not "video-play" and res is not "video-paused" and res is not "doc-paging" and res is not "waiting" then
        my writeLog("状态: " & res)
      end if
    end if

    if res is "incomplete" then
      my stopSession("雨课堂当前视频的平台完成度不足，已刷新检索；请检查当前视频。", true)
      return 2
    end if

    if res is "novideo" then
      my stopSession("该课程没有可自动播放的视频。请选择其他课程。", true)
      return 2
    end if

    if res is "all-complete" then
      my stopSession("该课程已经全部完成。", true)
      return 2
    end if

    if res is "done" then
      if site is "mooc" then
        my stopSession("慕课视频和文档已处理到课程末尾。", true)
      else
        my stopSession("雨课堂已播到最后一个视频。", true)
      end if
      return 2
    end if

    if res is "video-not-complete" or res is "doc-not-complete" or res is "video-starting" or res is "waiting-video" or res is "waiting-doc" or res is "waiting-tabs" or res is "waiting-chapter" or res is "waiting-section" or res is "waiting-menu" or res is "waiting-chapter-menu" or res is "waiting-section-menu" or res is "waiting-list" or res is "resume-none" then
      set stuckTicks to stuckTicks + 1
      if stuckTicks is greater than or equal to 15 then
        my stopSession("视频/文档已播放，但平台没有出现完成标记，已停止。请检查页面。", true)
      end if
    else
      set stuckTicks to 0
    end if
  on error errMsg number errNum
    set errorTicks to errorTicks + 1
    my writeStatus("error", "{}")
    my writeLog("执行页面脚本失败(" & errNum & "): " & errMsg)

    if my isFatalSafariError(errMsg, errNum) then
      set fatalTicks to fatalTicks + 1
      if fatalTicks is greater than or equal to 2 then
        set hintText to my permissionHint(errMsg, errNum)
        my stopSession(hintText, false)
        try
          display dialog hintText with title appTitle buttons {"好"} default button "好" with icon stop
        end try
      end if
    else if errorTicks is greater than or equal to 30 then
      my writeLog("连续失败 30 次，继续等待页面恢复")
      set errorTicks to 0
    end if
  end try

  return pollSeconds
end idle



on quit
  if sessionActive then
    set sessionActive to false
    my writeLog("用户退出")
    my cleanupSafari()
    my stopCaffeinate()
  else
    my stopCaffeinate()
  end if
  my writeStatus("stopped", "{}")
  my stopBridge()
  continue quit
end quit

on writeStatus(stateText, detailText)
  if statusFilePath is "" then return
  try
    set ts to do shell script "date +%s"
    set runFlag to "0"
    if sessionActive then set runFlag to "1"
    set payload to "updated=" & ts & linefeed & "running=" & runFlag & linefeed & "paused=" & my boolText(paused) & linefeed & "site=" & site & linefeed & "video=" & my boolText(videoOn) & linefeed & "doc=" & my boolText(docOn) & linefeed & "speed=" & speedText & linefeed & "state=" & (stateText as text) & linefeed & "detail=" & (detailText as text)
    do shell script "printf '%s' " & quoted form of payload & " > " & quoted form of statusFilePath
  end try
end writeStatus

on startBridge()
  if commandFilePath is "" then
    set supportDir to (POSIX path of (path to documents folder from user domain)) & "auto-command/data"
    do shell script "mkdir -p " & quoted form of supportDir
    set commandFilePath to supportDir & "/command.txt"
    set statusFilePath to supportDir & "/status.txt"
  end if

  try
    do shell script "rm -f " & quoted form of commandFilePath
    if bridgePid is not "" then
      try
        do shell script "kill " & bridgePid & " 2>/dev/null || true"
      end try
      set bridgePid to ""
    end if

    set portText to bridgePort as text
    do shell script "PIDS=$(lsof -nP -iTCP:" & portText & " -sTCP:LISTEN -t 2>/dev/null); if [ -n \"$PIDS\" ]; then kill $PIDS 2>/dev/null || true; fi"

    set serverPath to POSIX path of (path to resource "bridge_server.py")
    set p to do shell script "nohup /usr/bin/python3 " & quoted form of serverPath & " " & portText & " " & quoted form of commandFilePath & " >/dev/null 2>&1 & echo $!"
    set bridgePid to p as text
    my writeLog("本地桥接 pid " & bridgePid)
  on error errMsg
    my writeLog("本地桥接启动失败: " & errMsg)
  end try
end startBridge

on stopBridge()
  if bridgePid is "" then return
  try
    do shell script "if ps -p " & bridgePid & " -o command= | grep -q bridge_server.py; then kill " & bridgePid & "; fi"
  end try
  set bridgePid to ""
  try
    if commandFilePath is not "" then do shell script "rm -f " & quoted form of commandFilePath
  end try
end stopBridge

on processBridgeCommand()
  if commandFilePath is "" then return
  try
    set fileCheck to do shell script "test -f " & quoted form of commandFilePath & " && echo yes || echo no"
    if fileCheck is not "yes" then return
    set cmd to do shell script "cat " & quoted form of commandFilePath
    do shell script "rm -f " & quoted form of commandFilePath
    set cmd to my trimText(cmd)

    if cmd is "stop" then
      my writeLog("收到停止命令")
      my stopSession("自动化指令已停止。", true)
      return
    end if

    if cmd is "login-done" then
      try
        set targetTab to my findSiteTab()
        if targetTab is not missing value then
          tell application "Safari"
            do JavaScript "location.reload()" in targetTab
          end tell
        end if
      end try
      my writeStatus("waiting", "{}")
      return
    end if

    if cmd is "pause" then
      set paused to not paused
      if sessionActive then
        if paused then
          my writeStatus("paused", "{}")
        else
          my writeStatus("resumed", "{}")
        end if
      end if
      if paused then
        my writeLog("已暂停")
      else
        my writeLog("已继续")
      end if
      return
    end if

    if cmd starts with "discuss|" then
      set oldTID to AppleScript's text item delimiters
      set AppleScript's text item delimiters to "|"
      set parts to text items of cmd
      set AppleScript's text item delimiters to oldTID
      set courseURL to ""
      set courseName to ""
      set scopeArg to "teacher"
      set myNameArg to ""
      if (count of parts) is greater than or equal to 2 then set courseURL to item 2 of parts
      if (count of parts) is greater than or equal to 3 then set courseName to item 3 of parts
      if (count of parts) is greater than or equal to 4 then
        if item 4 of parts is "all" then set scopeArg to "all"
      end if
      if (count of parts) is greater than or equal to 5 then set myNameArg to item 5 of parts
      my writeLog("收到 AI 讨论命令: " & courseURL & " scope=" & scopeArg)
      my runDiscussion(courseURL, courseName, scopeArg, myNameArg)
      return
    end if

    if cmd starts with "start|" then
      set oldTID to AppleScript's text item delimiters
      set AppleScript's text item delimiters to "|"
      set parts to text items of cmd
      set AppleScript's text item delimiters to oldTID
      if (count of parts) is greater than or equal to 5 then
        set newSite to item 2 of parts
        set wantVideo to (item 3 of parts is "1")
        set wantDoc to (item 4 of parts is "1")
        set sp to item 5 of parts
        if sp is not "1" and sp is not "1.25" and sp is not "1.5" and sp is not "1.75" and sp is not "2" then set sp to "1.5"
        set courseText to ""
        if (count of parts) is greater than or equal to 6 then set courseText to item 6 of parts
        if newSite is "mooc" or newSite is "yuketang" then
          my writeLog("收到启动命令: " & cmd)
          my startSession(newSite, wantVideo, wantDoc, false, sp, courseText)
        end if
      end if
    end if
  on error errMsg
    my writeLog("命令处理失败: " & errMsg)
  end try
end processBridgeCommand

on trimText(t)
  set t to t as text
  repeat while t ends with linefeed or t ends with return
    set t to text 1 thru -2 of t
  end repeat
  repeat while t starts with space
    set t to text 2 thru -1 of t
  end repeat
  return t
end trimText

on runDiscussion(courseURL, courseName, scopeArg, myNameArg)
  if sessionActive then my stopSession("已切换到 AI 讨论。", false)
  set paused to false
  set site to "mooc"
  set videoOn to false
  set docOn to false
  set quizOn to false
  set speedText to "1.5"
  set sessionActive to true
  set lastState to "discussing"
  my startCaffeinate()
  my writeStatus("discussing", "{\"title\":\"教师主题 AI 讨论\",\"completion\":null}")
  set scriptPath to POSIX path of (path to resource "discussion_agent.py")
  set supportDir to (POSIX path of (path to documents folder from user domain)) & "auto-command/data"
  set logPath to supportDir & "/discussion.log"
  set reportPath to supportDir & "/reports/自动化指令-讨论报告.md"
  try
    do shell script "mkdir -p " & quoted form of supportDir
    set shellCmd to "/usr/bin/python3 " & quoted form of scriptPath & " --course-url " & quoted form of courseURL & " --course-name " & quoted form of courseName & " --scope " & quoted form of scopeArg & " --my-name " & quoted form of myNameArg & " >> " & quoted form of logPath & " 2>&1"
    with timeout of 1800 seconds
      do shell script shellCmd
    end timeout
    set sessionActive to false
    my stopCaffeinate()
    my writeLog("AI 讨论完成，报告: " & reportPath)
    my writeStatus("discussion-done", "{\"title\":\"教师主题 AI 讨论完成\",\"report\":\"" & reportPath & "\"}")
  on error errMsg
    set sessionActive to false
    my stopCaffeinate()
    my writeLog("AI 讨论失败: " & errMsg)
    my writeStatus("discussion-failed", "{\"title\":\"AI 讨论失败\",\"error\":\"" & errMsg & "\"}")
  end try
end runDiscussion

on startSession(newSite, wantVideo, wantDoc, wantQuiz, sp, selectedCourseURL)
  if sessionActive then my stopSession("已切换到新的任务。", false)

  set paused to false
  set site to newSite
  set videoOn to wantVideo
  set docOn to wantDoc
  set quizOn to wantQuiz
  set speedText to sp
  set lastState to ""
  set noTargetTicks to 0
  set errorTicks to 0
  set fatalTicks to 0
  set stuckTicks to 0
  set findError to ""
  set findErrorNum to 0

  try
    if site is "mooc" then
      set controllerJS to my decodeController("mooc")
    else
      set controllerJS to my decodeController("yuketang")
    end if
    set courseURL to ""
    if selectedCourseURL is not missing value then set courseURL to selectedCourseURL
    if courseURL is "" then error "没有收到课程 URL，请先在应用里选择课程。"
    my prepareCourseContext(courseURL, site)
  on error errMsg
    display dialog "控制脚本不可用：" & return & return & errMsg with title appTitle buttons {"好"} default button "好" with icon stop
    return
  end try

  try
    -- If Safari is running but all windows were closed, `make new document`
    -- can be ignored while Safari is restoring. Ask Launch Services to open
    -- the course URL first, then fall back to AppleScript.
    tell application "Safari" to set safariWindowCount to (count of windows)
    if safariWindowCount is 0 then
      try
        do shell script "open -a Safari " & quoted form of courseURL
        delay 3
      end try
    end if
    tell application "Safari"
      activate
      if (count of windows) is 0 then
        make new document with properties {URL:courseURL}
      else
        set targetTab to my findSiteTab()
        if targetTab is missing value then
          repeat with wi from 1 to count of windows
            repeat with ti from 1 to count of tabs of window wi
              try
                set u to URL of tab ti of window wi
                if u contains (my sitePrefix(site)) then
                  set targetTab to tab ti of window wi
                  exit repeat
                end if
              end try
            end repeat
            if targetTab is not missing value then exit repeat
          end repeat
        end if

        if targetTab is missing value then
          set targetTab to make new tab at end of tabs of front window with properties {URL:courseURL}
          set current tab of front window to targetTab
        else
          set current tab of front window to targetTab
          if site is "mooc" then
            set clearJS to "try{Object.keys(sessionStorage).forEach(function(k){if(k.indexOf('al_mooc_')===0)sessionStorage.removeItem(k);});}catch(e){};location.href='" & courseURL & "';"
            do JavaScript clearJS in targetTab
          else
            do JavaScript "try{Object.keys(sessionStorage).forEach(function(k){if(k.indexOf('ykt_')===0)sessionStorage.removeItem(k);});}catch(e){}" in targetTab
            set URL of targetTab to courseURL
          end if
        end if
      end if
    end tell
  on error errMsg number errNum
    my writeLog("打开课程失败(" & errNum & "): " & errMsg)
    set hintText to my permissionHint(errMsg, errNum)
    display dialog hintText with title appTitle buttons {"好"} default button "好" with icon stop
    return
  end try

  set sessionActive to true
  my writeStatus("starting", "{}")
  my startCaffeinate()
  my writeLog("开始任务: site=" & site & " video=" & (videoOn as text) & " doc=" & (docOn as text) & " speed=" & speedText)

end startSession

on stopSession(msg, doNotify)
  set paused to false
  set sessionActive to false
  set lastState to ""
  set stuckTicks to 0
  my writeStatus("stopped", "{}")
  my cleanupSafari()
  my stopCaffeinate()
  my writeLog("停止: " & msg)
end stopSession

on prepareCourseContext(courseURL, theSite)
  set oldTID to AppleScript's text item delimiters
  try
    set AppleScript's text item delimiters to "/"
    set parts to text items of courseURL
    if theSite is "yuketang" then
      set logIndex to 0
      repeat with i from 1 to count of parts
        if item i of parts is "studentLog" then set logIndex to i
      end repeat
      if logIndex > 0 and (count of parts) >= (logIndex + 1) then
        set courseID to item (logIndex + 1) of parts
        set yuketangCoursePrefix to "/v2/web/studentLog/" & courseID & "/"
        set yuketangVideoPrefix to "/v2/web/studentLog/" & courseID & "/"
      else
        set lmsIndex to 0
        repeat with i from 1 to count of parts
          if item i of parts is "lms" then set lmsIndex to i
        end repeat
        if lmsIndex > 0 and (count of parts) >= (lmsIndex + 2) then
          set courseHash to item (lmsIndex + 1) of parts
          set courseID to item (lmsIndex + 2) of parts
          set yuketangCoursePrefix to "/pro/lms/" & courseHash & "/" & courseID & "/"
          set yuketangVideoPrefix to "/lms-graph/" & courseID & "/video/"
        end if
      end if
    else
      set learnIndex to 0
      repeat with i from 1 to count of parts
        if item i of parts is "learn" then set learnIndex to i
      end repeat
      if learnIndex > 0 and (count of parts) >= (learnIndex + 1) then
        set courseID to item (learnIndex + 1) of parts
        set moocPrefix to "/mooc/learn/" & courseID & "/"
      end if
    end if
  end try
  set AppleScript's text item delimiters to oldTID
end prepareCourseContext

on isSafariLoginPage()
  try
    tell application "Safari"
      if (count of windows) is 0 then return false
      set u to URL of current tab of front window
      set t to name of current tab of front window
      set ul to u as text
      set tl to t as text
      if ul contains "passport" or ul contains "/login" or ul contains "/signin" or ul contains "/web/?next=" then return true
      if tl contains "登录" then return true
      try
        set bodyText to do JavaScript "((document.body&&document.body.innerText)||'').slice(0,1500)" in current tab of front window
        if bodyText contains "扫码登录" or bodyText contains "账号登录" or bodyText contains "密码登录" or bodyText contains "微信快捷登录" then return true
      end try
    end tell
  end try
  return false
end isSafariLoginPage

on findSiteTab()
  set findError to ""
  set findErrorNum to 0
  try
    tell application "Safari"
      -- MOOC 优先找具体内容页，避免停在目录页。
      if site is "mooc" then
        repeat with wi from 1 to count of windows
          repeat with ti from 1 to count of tabs of window wi
            try
              set u to URL of tab ti of window wi
              if u contains moocPrefix and u contains "/content/" and not (u ends with "/content") then return tab ti of window wi
            on error errMsg number errNum
              if my isFatalSafariError(errMsg, errNum) then
                set findError to errMsg
                set findErrorNum to errNum
              end if
            end try
          end repeat
        end repeat
      end if

      if site is "yuketang" then
        repeat with wi from 1 to count of windows
          repeat with ti from 1 to count of tabs of window wi
            try
              set u to URL of tab ti of window wi
              if u contains yuketangVideoPrefix then return tab ti of window wi
            on error errMsg number errNum
              if my isFatalSafariError(errMsg, errNum) then
                set findError to errMsg
                set findErrorNum to errNum
              end if
            end try
          end repeat
        end repeat
      end if

      repeat with wi from 1 to count of windows
        repeat with ti from 1 to count of tabs of window wi
          try
            set u to URL of tab ti of window wi
            if site is "yuketang" then
              if u contains yuketangCoursePrefix then return tab ti of window wi
            else
              if u contains moocPrefix then return tab ti of window wi
            end if
          on error errMsg number errNum
            if my isFatalSafariError(errMsg, errNum) then
              set findError to errMsg
              set findErrorNum to errNum
            end if
          end try
        end repeat
      end repeat
    end tell
  on error errMsg number errNum
    set findError to errMsg
    set findErrorNum to errNum
  end try
  return missing value
end findSiteTab

on sitePrefix(theSite)
  if theSite is "mooc" then return moocPrefix
  return yuketangCoursePrefix
end sitePrefix

on openControlPanel(panelPath)
  try
    do shell script "open -a Safari " & quoted form of panelPath
  on error errMsg
    display dialog "无法在 Safari 中打开控制面板。" & return & return & errMsg with title appTitle buttons {"好"} default button "好" with icon stop
  end try
end openControlPanel

on cleanupSafari()
  set js to "(()=>{['al-auto-badge','ykt-auto-continue-badge'].forEach(id=>{const b=document.getElementById(id);if(b)b.remove();});window.__AL_MOOC_STATE=null;window.__yktAutoContinueState=null;return 'cleaned';})()"
  try
    tell application "Safari"
      repeat with wi from 1 to count of windows
        repeat with ti from 1 to count of tabs of window wi
          try
            set u to URL of tab ti of window wi
            if (u contains yuketangCoursePrefix) or (u contains yuketangVideoPrefix) or (u contains moocPrefix) then
              with timeout of 5 seconds
                do JavaScript js in tab ti of window wi
              end timeout
            end if
          end try
        end repeat
      end repeat
    end tell
  end try
end cleanupSafari

on decodeController(kind)
  if kind is "mooc" then
    if moocJSBase64 starts with "__MOOC" then error "构建时没有嵌入 mooc.js"
    return do shell script "printf %s " & quoted form of moocJSBase64 & " | base64 -D"
  else
    if yuketangJSBase64 starts with "__YUKETANG" then error "构建时没有嵌入 yuketang.js"
    return do shell script "printf %s " & quoted form of yuketangJSBase64 & " | base64 -D"
  end if
end decodeController

on queryValue(q, key)
  set oldTID to AppleScript's text item delimiters
  set AppleScript's text item delimiters to "&"
  set parts to text items of q
  set AppleScript's text item delimiters to oldTID
  repeat with p in parts
    set ps to p as text
    if ps starts with (key & "=") then
      return text ((count of key) + 2) thru -1 of ps
    end if
  end repeat
  return ""
end queryValue

on boolText(v)
  if v then return "true"
  return "false"
end boolText

on resetLog()
  try
    set logDir to POSIX path of (path to library folder from user domain) & "Logs"
    do shell script "mkdir -p " & quoted form of logDir
    set logFilePath to logDir & "/AutomatedCommands.log"
    do shell script ": > " & quoted form of logFilePath
  end try
end resetLog

on writeLog(msg)
  try
    if logFilePath is "" then return
    set ts to do shell script "date '+%Y-%m-%d %H:%M:%S'"
    do shell script "printf '%s\\n' " & quoted form of (ts & "  " & msg) & " >> " & quoted form of logFilePath
  end try
end writeLog

on startCaffeinate()
  if caffeinatePid is not "" then return
  try
    set p to do shell script "nohup caffeinate -dimsu -w \"$(pgrep -x Safari | head -1)\" >/dev/null 2>&1 & echo $!"
    set caffeinatePid to p as text
    my writeLog("防休眠 pid " & caffeinatePid)
  on error errMsg
    my writeLog("防休眠失败: " & errMsg)
  end try
end startCaffeinate

on stopCaffeinate()
  if caffeinatePid is "" then return
  try
    do shell script "if ps -p " & caffeinatePid & " -o comm= | grep -q caffeinate; then kill " & caffeinatePid & "; fi"
  end try
  set caffeinatePid to ""
end stopCaffeinate

on isFatalSafariError(errMsg, errNum)
  set m to errMsg as text
  if errNum is -1743 then return true
  if m contains "not authorized" then return true
  if m contains "Not authorized" then return true
  if m contains "JavaScript" and (m contains "not allowed" or m contains "不允许") then return true
  if m contains "Apple Event" and m contains "not allowed" then return true
  return false
end isFatalSafariError

on permissionHint(errMsg, errNum)
  set m to errMsg as text
  if errNum is -1743 or m contains "not authorized" or m contains "Not authorized" then
    return "没有获得控制 Safari 的权限。" & return & return & "请打开：系统设置 > 隐私与安全性 > 自动化，勾选“自动化指令”下面的 Safari，然后重新点开始。"
  else
    return "Safari 不允许通过 Apple 事件执行 JavaScript。" & return & return & "请在 Safari 菜单栏打开：开发 > 允许 Apple 事件中的 JavaScript。" & return & return & "如果没有“开发”菜单，先在 Safari 设置 > 高级 中勾选“显示网页开发者功能”。"
  end if
end permissionHint


