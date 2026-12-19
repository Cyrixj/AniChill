(() => {
  const endpoint = "https://raw.githubusercontent.com/Cyrixj/AniChill/main/Fixtures/network-catalog.json";
  async function catalog() {
    const r = await fetchv2(endpoint, {Accept:"application/json"}, "GET", null, {followRedirects:false,maxBytesHint:16384});
    if (!r.ok || r.bodyDropped) throw new Error("Catalogue unavailable");
    return await r.json();
  }
  const card = row => ({id:row.id,href:row.id,title:row.title});
  async function lookup(ref) {
    const row = (await catalog()).find(row => row.id === ref);
    if (!row) throw new Error("Unknown title");
    return row;
  }
  globalThis.searchResults = async query => (await catalog()).filter(row => row.title.toLowerCase().includes(String(query).trim().toLowerCase())).map(card);
  globalThis.extractDetails = async ref => { const row = await lookup(ref); return {...card(row),description:row.description}; };
  globalThis.extractEpisodes = async ref => (await lookup(ref)).episodes.map(ep => ({number:ep.number,href:ep.id,title:ep.title,subAvailable:true,dubAvailable:false}));
  globalThis.extractStreamUrl = async (ref,language) => {
    const episode = (await catalog()).flatMap(row => row.episodes).find(ep => ep.id === ref);
    if (!episode || language !== "sub") throw new Error("Unknown episode or language");
    return {url:episode.url,streamType:"mp4",headers:{},isLive:false};
  };
})();
