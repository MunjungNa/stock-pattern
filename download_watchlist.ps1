param(
    [string]$Watchlist = 'watchlist.txt',
    [string]$DataDir = 'to\ohlc\data'
)
@'
import re, sys, time, pathlib, json, requests, pandas as pd

repo = pathlib.Path(sys.argv[1]).resolve()
watchlist_arg = sys.argv[2] if len(sys.argv) > 2 and sys.argv[2] else 'watchlist.txt'
data_dir_arg = sys.argv[3] if len(sys.argv) > 3 and sys.argv[3] else 'to/ohlc/data'
watchlist = pathlib.Path(watchlist_arg)
if not watchlist.is_absolute():
    watchlist = repo / watchlist
data_dir = pathlib.Path(data_dir_arg)
if not data_dir.is_absolute():
    data_dir = repo / data_dir
data_dir.mkdir(parents=True, exist_ok=True)
lines = watchlist.read_text(encoding='utf-8-sig').splitlines()
symbols = dict.fromkeys(
    line.split('#')[0].strip().upper() for line in lines if line.split('#')[0].strip()
)
headers = {'User-Agent': 'Mozilla/5.0', 'Referer': 'https://finance.sina.com.cn/'}
cn_re = re.compile(r'\d{6}(?:\.(?:SH|SS|SZ|BJ))?')

def cn_tencent_code(sym):
    suffix = ''
    code = sym
    if '.' in sym:
        code, suffix = sym.split('.', 1)
    suffix = suffix.upper()
    if suffix in ('SH', 'SS'):
        prefix = 'sh'
    elif suffix == 'SZ':
        prefix = 'sz'
    elif suffix == 'BJ':
        prefix = 'bj'
    elif code.startswith(('5', '6', '9')):
        prefix = 'sh'
    elif code.startswith(('4', '8')):
        prefix = 'bj'
    else:
        prefix = 'sz'
    return f'{prefix}{code}'

def get_tencent_cn(sym):
    # A-share: 腾讯 fqkline 前复权日线，约 800 根（≈3 年）
    full = cn_tencent_code(sym)
    r = requests.get(
        'https://web.ifzq.gtimg.cn/appstock/app/fqkline/get',
        params={'param': f'{full},day,,,800,qfq'},
        headers={'User-Agent': 'Mozilla/5.0', 'Referer': 'https://gu.qq.com/'},
        timeout=20,
    )
    r.raise_for_status()
    node = (r.json().get('data') or {}).get(full) or {}
    rows = node.get('qfqday') or node.get('day') or []
    records = []
    for row in rows:
        if not isinstance(row, (list, tuple)) or len(row) < 6:
            continue
        try:
            records.append({
                'Date': str(row[0]), 'Open': float(row[1]), 'Close': float(row[2]),
                'High': float(row[3]), 'Low': float(row[4]), 'Volume': float(row[5]),
            })
        except (TypeError, ValueError):
            continue
    if not records:
        return pd.DataFrame()
    df = pd.DataFrame(records)
    df['Date'] = pd.to_datetime(df['Date'], errors='coerce')
    df = df.dropna(subset=['Date']).drop_duplicates(subset=['Date'], keep='last')
    df = df.set_index('Date').sort_index()
    bad = (df[['Open', 'High', 'Low', 'Close']] <= 0).any(axis=1)
    bad |= df['High'] < df[['Open', 'Close', 'Low']].max(axis=1) - 1e-6
    bad |= df['Low'] > df[['Open', 'Close', 'High']].min(axis=1) + 1e-6
    if bad.any():
        print(f'{sym}: dropped {int(bad.sum())} invalid OHLC rows', flush=True)
        df = df.loc[~bad]
    df['Volume'] = pd.to_numeric(df['Volume'], errors='coerce').fillna(0).clip(lower=0)
    return df[['Open', 'High', 'Low', 'Close', 'Volume']]

def get_sina(sym):
    # A-share: 600519.SH / 000001.SZ（腾讯复权日线）
    if cn_re.fullmatch(sym):
        return get_tencent_cn(sym)

    # HK-share: 0700.HK / 00700.HK (via akshare/Sina, old HK_MinKService endpoint is dead)
    if re.fullmatch(r'\d{1,5}\.HK', sym):
        import akshare as ak
        code = sym.split('.')[0].zfill(5)
        raw = ak.stock_hk_hist_sina(symbol=code)
        if raw is None or raw.empty:
            return pd.DataFrame()
        df = raw.rename(columns={'date': 'Date', 'open': 'Open', 'high': 'High',
                                 'low': 'Low', 'close': 'Close', 'volume': 'Volume'})
        df = df[['Date', 'Open', 'High', 'Low', 'Close', 'Volume']].copy()
        df = df.dropna()

    # London spot gold (XAU/USD): XAU or XAUUSD
    elif sym in ('XAU', 'XAUUSD'):
        url = 'https://stock.finance.sina.com.cn/futures/api/jsonp.php/var%20t=/GlobalFuturesService.getGlobalFuturesDailyKLine?symbol=XAU'
        r = requests.get(url, headers=headers, timeout=20)
        r.raise_for_status()
        m = re.search(r'\[.*\]', r.text, re.S)
        if not m:
            return pd.DataFrame()
        js = json.loads(m.group(0))
        if not js:
            return pd.DataFrame()
        rows = [{'Date': x['date'], 'Open': float(x['open']), 'High': float(x['high']),
                 'Low': float(x['low']), 'Close': float(x['close']),
                 'Volume': float(x.get('volume') or 0)} for x in js]
        df = pd.DataFrame(rows)

    # Korean stock (KRX): 000660.KS (SK hynix) / 000660.KQ
    elif re.fullmatch(r'\d{6}\.(?:KS|KQ)', sym):
        code = sym.split('.')[0]
        url = f'https://fchart.stock.naver.com/sise.nhn?symbol={code}&timeframe=day&count=1500&requestType=0'
        r = requests.get(url, headers=headers, timeout=20)
        r.raise_for_status()
        items = re.findall(r'data="(\d{8})\|([\d.]+)\|([\d.]+)\|([\d.]+)\|([\d.]+)\|([\d.]+)"', r.text)
        if not items:
            return pd.DataFrame()
        rows = [{'Date': f'{d[:4]}-{d[4:6]}-{d[6:]}', 'Open': float(o), 'High': float(h),
                 'Low': float(l), 'Close': float(c), 'Volume': float(v)}
                for d, o, h, l, c, v in items]
        df = pd.DataFrame(rows)

    # US-share: AAPL / MSFT / BRK-B
    else:
        url = f'https://stock.finance.sina.com.cn/usstock/api/jsonp_v2.php/var%20t=/US_MinKService.getDailyK?symbol={sym.lower()}'
        r = requests.get(url, headers=headers, timeout=15)
        r.raise_for_status()
        m = re.search(r'\[.*\]', r.text, re.S)
        if not m:
            return pd.DataFrame()
        js = json.loads(m.group(0))
        if not js:
            return pd.DataFrame()
        rows = [{'Date': x['d'], 'Open': float(x['o']), 'High': float(x['h']),
                 'Low': float(x['l']), 'Close': float(x['c']), 'Volume': float(x['v'])} for x in js]
        df = pd.DataFrame(rows)

    df['Date'] = pd.to_datetime(df['Date'])
    df = df.dropna(subset=['Date']).set_index('Date').sort_index()
    cutoff = pd.Timestamp.today().normalize() - pd.DateOffset(years=2)
    df = df[df.index >= cutoff]
    return df

failed = []
for s in symbols:
    if not s:
        continue
    if not re.fullmatch(r'[A-Z0-9]+(?:[.-][A-Z0-9]+)*', s):
        print(f'{s}: invalid ticker, skipped', flush=True)
        failed.append(s)
        continue
    try:
        data = get_sina(s)
    except Exception as e:
        print(f'{s}: download failed: {e}', flush=True)
        failed.append(s)
        continue
    if data.empty:
        print(f'{s}: no data. Existing CSV unchanged.', flush=True)
        failed.append(s)
        continue
    data.to_csv(data_dir / f'{s.lower()}.csv', date_format='%Y-%m-%d')
    print(s, data.index[-1].date(), flush=True)
    time.sleep(1)

if failed:
    print('Skipped:', ', '.join(failed), flush=True)
'@ | python - "$PSScriptRoot" "$Watchlist" "$DataDir"
