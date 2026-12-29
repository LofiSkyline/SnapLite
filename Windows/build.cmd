@echo off
setlocal
rem The MSVC include prefix must use the same encoding in CMake and Ninja.
for /f "tokens=2 delims=:" %%P in ('chcp') do set "ORIGINAL_CP=%%P"
chcp 65001 >nul
call :build
set "STATUS=%ERRORLEVEL%"
if defined ORIGINAL_CP chcp %ORIGINAL_CP% >nul
exit /b %STATUS%

:build
cd /d "%~dp0"
if not defined VCToolsInstallDir (
    for /f "usebackq tokens=*" %%I in (`"%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VSROOT=%%I"
    if not defined VSROOT exit /b 1
    call :setup
    if errorlevel 1 exit /b 1
)
if /i not "%VSCMD_ARG_TGT_ARCH%"=="x64" (
    echo Please use an x64 target developer prompt.
    exit /b 1
)
cmake -S . -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_CXX_COMPILER=cl.exe
if errorlevel 1 exit /b 2
cmake --build build --parallel 3
if errorlevel 1 exit /b 3
ctest --test-dir build --output-on-failure
exit /b %ERRORLEVEL%

:setup
set "host=x64"
if /I "%PROCESSOR_ARCHITECTURE%"=="ARM64" set "host=arm64"
call "%VSROOT%\Common7\Tools\VsDevCmd.bat" -no_logo -arch=x64 -host_arch=%host%
exit /b %ERRORLEVEL%
