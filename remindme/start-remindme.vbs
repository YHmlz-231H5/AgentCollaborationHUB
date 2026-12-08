Set fso = CreateObject("Scripting.FileSystemObject")
root = fso.GetParentFolderName(WScript.ScriptFullName)
Set sh = CreateObject("WScript.Shell")
sh.Run "pwsh.exe -NoProfile -STA -WindowStyle Hidden -File """ & root & "\remindme.ps1""", 0, False
