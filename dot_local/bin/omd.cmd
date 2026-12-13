@echo off & pwsh.exe -NoLogo -NoProfile -File "%~dp0omd.ps1" %* & call exit /b %%ERRORLEVEL%%
