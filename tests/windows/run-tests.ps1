# tests/windows/run-tests.ps1: the backend's tests on Windows. `nix build .#tests-windows` puts it beside the test program and
# the DLL; copy that directory to a Windows machine and run it there:
#   powershell -NoProfile -ExecutionPolicy Bypass -File run-tests.ps1
$said = & (Join-Path $PSScriptRoot 'tst_package_manager_ui_backend.exe') (Join-Path $PSScriptRoot 'libpackage_manager_ui_backend.dll') 2>&1 | Out-String
$code = $LASTEXITCODE
$said.TrimEnd()
if ($code -eq 0 -and $said.Contains('PM_UI_BACKEND_TESTS_OK') -and -not $said.Contains('Skipping')) { 'PASSED'; exit 0 }
"FAILED (exit code $code)"; exit 1
