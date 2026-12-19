(() => {
  const ref = "https://example.com/anichill/async";
  const card = {id:ref,href:ref,title:"AniChill Async Preview",image:""};
  const clip = ref + "/clip";
  const ensure = (actual, expected) => {if(actual !== expected) throw new Error("Unknown item");};
  globalThis.searchResults = async query => card.title.toLowerCase().includes(String(query).toLowerCase()) ? [card] : [];
  globalThis.extractDetails = async id => {ensure(id,ref);return {...card,description:"Original async module fixture"};};
  globalThis.extractEpisodes = async id => {ensure(id,ref);return [{number:1,href:clip,title:"Preview",subAvailable:true,dubAvailable:false}];};
  globalThis.extractStreamUrl = async (href,lang) => {ensure(href,clip);ensure(lang,"sub");return {url:"https://example.com/anichill-original-demo.mp4",streamType:"mp4",headers:{},isLive:false};};
})();
