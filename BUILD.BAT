@echo off
rem Build XERO QUEST (run inside DOSBox, NASM must be on the path)
nasm -f bin quest.asm -o QUEST.COM -l QUEST.LST
if errorlevel 1 goto failed
echo Build OK: QUEST.COM
goto end
:failed
echo Build FAILED
:end
