Set sh = CreateObject("WScript.Shell")
Set fso = CreateObject("Scripting.FileSystemObject")
dir = fso.GetParentFolderName(WScript.ScriptFullName)
If WScript.Arguments.Count > 0 And LCase(WScript.Arguments(0)) = "-bridge" Then
  sh.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & dir & "\kdocs_bridge.ps1""", 0, False
Else
  extra = ""
  If WScript.Arguments.Count > 0 Then
    extra = " " & WScript.Arguments(0)
  End If
  sh.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & dir & "\updater.ps1""" & extra, 0, False
End If
