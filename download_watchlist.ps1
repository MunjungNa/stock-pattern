@'
import re, time, pathlib, json, requests, pandas as pd

watchlist = pathlib.Path(r'D:\Repository\stock-pattern-main\watchlist.txt')
data_dir = pathlib.Path(r'D:\Repository\stock-pattern-main\to\ohlc\data')
data_dir.mkdir(parents=True, exist_ok=True)
lines = watchlist.read_text(encoding='utf-8-sig').splitlines()
symbols = dict.fromkeys(line.split('#')[0].strip().upper() for line in lines)
headers = {'User-Agent': 'Mozilla/5.0', 'Referer': 'https://finance.sina.com.cn/'}

def get_sina(sym):
    # A-share: 600519.SS / 000001.SZ / 600519
    if re.fullmatch(r'\d{6}(?:\.(?:SS|SZ))?', sym):
        code = sym.split('.')[0]
        prefix = 'sh' if code.startswith(('5', '6', '9')) else 'sz'
        url = f'https://money.finance.sina.com.cn/quotes_service/api/json_v2.php/CN_MarketData.getKLineData?symbol={prefix}{code}&scale=240&ma=no&datalen=800'
        r = requests.get(url, headers=headers, timeout=15)
        r.raise_for_status()
        js = r.json()
        if not js:
            return pd.DataFrame()
        rows = [{'Date': x['day'], 'Open': float(x['open']), 'High': float(x['high']),
                 'Low': float(x['low']), 'Close': float(x['close']), 'Volume': float(x['volume'])} for x in js]
        df = pd.DataFrame(rows)

    # HK-share: 0700.HK / 00700.HK (via akshare/Sina, old HK_MinKService endpoint is dead)
    elif re.fullmatch(r'\d{1,5}\.HK', sym):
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
    data.to_csv(data_dir / f'{s}.csv', date_format='%Y-%m-%d')
    print(s, data.index[-1].date(), flush=True)
    time.sleep(1)

if failed:
    print('Skipped:', ', '.join(failed), flush=True)
'@ | python -