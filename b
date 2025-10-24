# app.py
import math
import requests
import streamlit as st

COINGECKO = "https://api.coingecko.com/api/v3"
LLAMA = "https://api.llama.fi"

WEIGHTS = {
    "market_activity": 20,
    "developer_activity": 15,
    "onchain_usage": 20,
    "community": 15,
    "tokenomics": 15,
    "narrative": 15,
}

HOT_NARRATIVE_KEYS = {
    "ai", "artificial intelligence", "agent", "depin", "real world assets", "rwa",
    "layer 2", "l2", "modular", "restaking", "data availability", "bitcoin layer",
    "liquid staking", "lsd", "gaming", "gamefi", "privacy", "zk", "stablecoin",
    "perps", "dex", "liquidity", "infrastructure", "oracle", "cross-chain",
}

def get_json(url, params=None):
    try:
        r = requests.get(url, params=params, timeout=20)
        if r.status_code == 200:
            return r.json()
    except requests.RequestException:
        pass
    return None

def clamp(x, lo, hi): return max(lo, min(hi, x))

def classify(score):
    if score >= 80: return "Stronghold", "🟢"
    if score >= 50: return "Speculative", "🟡"
    return "Scrap", "🔴"

@st.cache_data(show_spinner=False, ttl=3600)
def list_coins():
    return get_json(f"{COINGECKO}/coins/list?include_platform=true") or []

def find_coingecko_id(query):
    coins = list_coins()
    q = (query or "").strip().lower()
    if not q: return None
    for c in coins:
        if c.get("id","").lower() == q:
            return c["id"]
    symbol_matches = [c for c in coins if c.get("symbol","").lower() == q]
    if symbol_matches:
        return symbol_matches[0]["id"]
    for c in coins:
        if q in c.get("name","").lower():
            return c["id"]
    return None

@st.cache_data(show_spinner=False, ttl=180)
def get_coin_data(coin_id):
    params = {
        "localization": "false", "tickers": "false",
        "market_data": "true", "community_data": "true",
        "developer_data": "true", "sparkline": "false"
    }
    return get_json(f"{COINGECKO}/coins/{coin_id}", params=params)

@st.cache_data(show_spinner=False, ttl=300)
def get_llama_protocol(slug):
    if not slug: return None
    return get_json(f"{LLAMA}/protocol/{slug}")

def score_market_activity(m):
    w = WEIGHTS["market_activity"]
    if not m: return int(0.3*w), "Missing market data"
    mcap = (m.get("market_cap") or {}).get("usd")
    vol  = (m.get("total_volume") or {}).get("usd")
    liq  = clamp(m.get("liquidity_score") or 0, 0, 1)
    if not mcap or not vol:
        return int(0.3*w), "Missing mcap/volume"
    vmr = vol/mcap if mcap>0 else 0
    if vmr >= 0.1: vmr_pts, vmr_note = 0.75*w, "VMR ≥ 0.1"
    elif vmr >= 0.03: vmr_pts, vmr_note = 0.55*w, "VMR ≥ 0.03"
    elif vmr >= 0.01: vmr_pts, vmr_note = 0.40*w, "VMR ≥ 0.01"
    else: vmr_pts, vmr_note = 0.20*w, "VMR < 0.01"
    liq_pts = 0.25*w*liq
    return int(clamp(vmr_pts+liq_pts,0,w)), f"{vmr_note}; Liquidity ~{liq:.2f}"

def score_developer_activity(dev):
    w = WEIGHTS["developer_activity"]
    if not dev: return int(0.2*w), "Missing developer data"
    commits = dev.get("commit_count_4_weeks") or 0
    stars = dev.get("stars") or 0
    forks = dev.get("forks") or 0
    subs  = dev.get("subscribers") or 0
    if commits >= 50: c_pts, c_note = 0.6*w, "50+ commits/4w"
    elif commits >= 15: c_pts, c_note = 0.45*w, "15–49 commits/4w"
    elif commits >= 1: c_pts, c_note = 0.3*w, "1–14 commits/4w"
    else: c_pts, c_note = 0.05*w, "0 commits/4w"
    pop_norm = clamp((stars+forks+subs)/5000, 0, 1)
    pop_pts = 0.4*w*pop_norm
    return int(clamp(c_pts+pop_pts,0,w)), f"{c_note}; popularity ~{pop_norm:.2f}"

def score_onchain_usage(llama):
    w = WEIGHTS["onchain_usage"]
    if not llama: return int(0.35*w), "No TVL (fallback)"
    tvl_series = llama.get("tvl")
    if not isinstance(tvl_series,list) or not tvl_series:
        return int(0.35*w), "No TVL series"
    latest = tvl_series[-1].get("totalLiquidityUSD") or tvl_series[-1].get("tvl") or 0
    earlier = tvl_series[max(0,len(tvl_series)-30)].get("totalLiquidityUSD") or tvl_series[max(0,len(tvl_series)-30)].get("tvl") or 0
    growth = (latest-earlier)/earlier if earlier>0 else 0
    if latest >= 1e9: base, note = 0.6*w, "TVL ≥ $1B"
    elif latest >= 1e8: base, note = 0.45*w, "TVL ≥ $100M"
    elif latest >= 1e7: base, note = 0.30*w, "TVL ≥ $10M"
    else: base, note = 0.15*w, "TVL < $10M"
    if growth >= 0.25: g_pts, g_note = 0.25*w, "TVL +25%/30d"
    elif growth >= 0.05: g_pts, g_note = 0.15*w, "TVL +5–25%/30d"
    elif growth <= -0.25: g_pts, g_note = -0.1*w, "TVL −25%+/30d"
    else: g_pts, g_note = 0.05*w, "TVL flat"
    return int(clamp(base+g_pts,0,w)), f"{note}; {g_note}; latest ≈ ${latest:,.0f}"

def score_community(comm):
    w = WEIGHTS["community"]
    if not comm: return int(0.3*w), "Missing community data"
    tw = comm.get("twitter_followers") or 0
    reds = comm.get("reddit_subscribers") or 0
    reddit_act = (comm.get("reddit_average_comments_48h") or 0) + (comm.get("reddit_average_posts_48h") or 0)
    tw_norm = clamp(math.log10(max(tw,1))/6, 0, 1)
    rd_norm = clamp(math.log10(max(reds,1))/5, 0, 1)
    act_norm = clamp(reddit_act/50, 0, 1)
    score = int(clamp(0.6*w*tw_norm + 0.25*w*rd_norm + 0.15*w*act_norm, 0, w))
    return score, f"TW {tw:,}; RD {reds:,}"

def score_tokenomics(m):
    w = WEIGHTS["tokenomics"]
    if not m: return int(0.3*w), "Missing market data"
    circ = m.get("circulating_supply") or 0
    maxs = m.get("max_supply")
    fdv = (m.get("fully_diluted_valuation") or {}).get("usd")
    mcap = (m.get("market_cap") or {}).get("usd")
    if maxs and maxs > 0:
        c_ratio = circ/maxs
        if c_ratio >= 0.8: circ_pts, c_note = 0.45*w, "Circulating ≥80%"
        elif c_ratio >= 0.5: circ_pts, c_note = 0.35*w, "Circulating 50–80%"
        else: circ_pts, c_note = 0.2*w, "Circulating <50%"
    else:
        circ_pts, c_note = 0.25*w, "No max supply"
    if fdv and mcap and mcap>0:
        ratio = fdv/mcap
        if ratio <= 1.5: fdv_pts, f_note = 0.45*w, "FDV/MCap ≤1.5"
        elif ratio <= 3: fdv_pts, f_note = 0.3*w, "FDV/MCap ≤3"
        else: fdv_pts, f_note = 0.15*w, "FDV/MCap >3"
    else:
        fdv_pts, f_note = 0.25*w, "FDV/MCap unknown"
    return int(clamp(circ_pts+fdv_pts,0,w)), f"{c_note}; {f_note}"

def score_narrative(categories, rank):
    w = WEIGHTS["narrative"]
    cats = [c.lower() for c in (categories or [])]
    hot_hits = sum(1 for c in cats for k in HOT_NARRATIVE_KEYS if k in c)
    if hot_hits >= 2: base, cnote = 0.55*w, "Multiple hot narratives"
    elif hot_hits == 1: base, cnote = 0.40*w, "In a hot narrative"
    else: base, cnote = 0.20*w, "No hot narrative"
    bonus = 0
    if isinstance(rank,int) and rank>0:
        if rank <= 25: bonus = 0.35*w
        elif rank <= 100: bonus = 0.2*w
        elif rank <= 250: bonus = 0.1*w
    return int(clamp(base+bonus,0,w)), f"{cnote}"

st.set_page_config(page_title="Altcoin Health Score", page_icon="📊", layout="centered")

st.title("📊 Altcoin Health Score")
st.caption("Stronghold (80–100) • Speculative (50–79) • Scrap (0–49)")

col1, col2 = st.columns([2,1])
with col1:
    query = st.text_input("Coin name or symbol", placeholder="e.g., solana or sol")
with col2:
    llama_slug = st.text_input("DeFiLlama slug (optional)", placeholder="e.g., aave")

if st.button("Analyze", type="primary"):
    if not query:
        st.error("Please enter a coin name or symbol.")
        st.stop()

    coin_id = find_coingecko_id(query)
    if not coin_id:
        st.error("Could not find that asset on CoinGecko.")
        st.stop()

    data = get_coin_data(coin_id)
    if not data:
        st.error("Failed to fetch coin details from CoinGecko.")
        st.stop()

    mkt = data.get("market_data") or {}
    dev = data.get("developer_data") or {}
    comm = data.get("community_data") or {}
    rank = (mkt.get("market_cap_rank") if mkt else None)
    name = data.get("name", "").strip()
    symbol = (data.get("symbol","") or "").upper()
    cats = data.get("categories") or []

    llama = get_llama_protocol(llama_slug) if llama_slug else None

    s1, n1 = score_market_activity(mkt)
    s2, n2 = score_developer_activity(dev)
    s3, n3 = score_onchain_usage(llama)
    s4, n4 = score_community(comm)
    s5, n5 = score_tokenomics(mkt)
    s6, n6 = score_narrative(cats, rank)

    total = s1+s2+s3+s4+s5+s6
    tier, emoji = classify(total)

    st.subheader(f"{name} ({symbol})  —  Rank: {rank if rank else '—'}")
    st.metric("Total Score", f"{total}/100", tier + " " + emoji)

    st.progress(total/100)

    st.markdown("### Breakdown")
    st.write({
        "Market Activity": f"{s1}/{WEIGHTS['market_activity']} — {n1}",
        "Developer Activity": f"{s2}/{WEIGHTS['developer_activity']} — {n2}",
        "On-Chain Usage": f"{s3}/{WEIGHTS['onchain_usage']} — {n3}",
        "Community": f"{s4}/{WEIGHTS['community']} — {n4}",
        "Tokenomics & Treasury": f"{s5}/{WEIGHTS['tokenomics']} — {n5}",
        "Narrative Fit": f"{s6}/{WEIGHTS['narrative']} — {n6}",
        "Categories (CG)": ", ".join(cats) if cats else "—",
        "DeFiLlama": llama_slug or "— (fallback used)",
    })

    st.info("Tip: Adjust weights, thresholds, or HOT_NARRATIVE_KEYS in the code to match your thesis.")

