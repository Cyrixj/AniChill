(() => {
  const endpoint = "https://raw.githubusercontent.com/Cyrixj/AniChill/main/Fixtures/network-catalog.json";
  const low = "https://raw.githubusercontent.com/Cyrixj/AniChill/main/Fixtures/discovery-motion-144.mp4";
  async function catalog(query = "") {
    const r = await fetchv2(endpoint + "?q=" + encodeURIComponent(query), {Accept:"application/json"}, "GET", null, {followRedirects:false,maxBytesHint:16384});
    if (!r.ok || r.bodyDropped) throw new Error("Catalogue unavailable");
    return await r.json();
  }
  const card = row => ({id:row.id,href:row.id,title:row.title});
  async function lookup(ref) {
    const row = (await catalog()).find(row => row.id === ref);
    if (!row) throw new Error("Unknown title");
    return row;
  }
  globalThis.searchResults = async query => (await catalog(String(query))).filter(row => row.title.toLowerCase().includes(String(query).trim().toLowerCase())).map(card);
  globalThis.discoveryHome = async () => ({sections:[{id:"originals",title:"Original previews",style:"landscape",items:(await catalog()).map(card)}]});
  globalThis.discoveryFeed = async (id,page) => {if(id!=="originals"||!Number.isInteger(page)||page<1) throw new Error("Unknown feed"); return {items:page===1?(await catalog()).map(card):[],page,hasMore:false};};
  globalThis.extractDetails = async ref => {const row=await lookup(ref);return {...card(row),description:row.description};};
  globalThis.extractEpisodes = async ref => (await lookup(ref)).episodes.map(ep=>({number:ep.number,href:ep.id,title:ep.title,subAvailable:true,dubAvailable:false}));
  globalThis.extractStreamUrl = async (ref,language,fresh) => {
    const episode=(await catalog()).flatMap(row=>row.episodes).find(ep=>ep.id===ref);
    if(!episode||language!=="sub"||typeof fresh!=="boolean") throw new Error("Unknown episode or invalid request");
    return {streams:["270p",episode.url,"144p",low],streamType:"mp4",headers:{},isLive:false};
  };
})();
