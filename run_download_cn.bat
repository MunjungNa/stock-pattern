@echo off
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0download_watchlist.ps1" -Watchlist watchlist_cn.txt -DataDir to\ohlc\data_cn
pause
