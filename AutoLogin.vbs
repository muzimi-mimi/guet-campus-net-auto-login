'=============================================================
' Campus portal auto-login - silent launcher (startup item)
'
' Called by Startup\Portal-AutoLogin.lnk :
'   wscript.exe "D:\codex\PortalAutoLogin\AutoLogin.vbs"
'
' Runs AutoLogin.ps1 with no visible window.
' This file is pure ASCII on purpose: wscript reads .vbs as ANSI,
' so any non-ASCII text here would be garbled.
' Failure details go to AutoLogin.log; nothing is shown to the
' user during boot (a dialog would block the login screen).
'=============================================================
Option Explicit

Dim fso, shell, baseDir, ps1, cmd

Set fso   = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")

baseDir = fso.GetParentFolderName(WScript.ScriptFullName)
ps1     = baseDir & "\AutoLogin.ps1"

If Not fso.FileExists(ps1) Then
    MsgBox "AutoLogin.ps1 not found:" & vbCrLf & ps1, 16, "Portal AutoLogin"
    WScript.Quit 1
End If

If Not fso.FolderExists(baseDir & "\lib") Then
    MsgBox "lib folder missing, cannot run:" & vbCrLf & baseDir & "\lib", 16, "Portal AutoLogin"
    WScript.Quit 1
End If

shell.CurrentDirectory = baseDir

cmd = "powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & ps1 & """"

On Error Resume Next
shell.Run cmd, 0, False
If Err.Number <> 0 Then
    MsgBox "Failed to start AutoLogin.ps1:" & vbCrLf & Err.Description, 16, "Portal AutoLogin"
    WScript.Quit 1
End If
