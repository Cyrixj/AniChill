// Open Cinema: Blender's Creative Commons films, resolved through the
// Internet Archive's public metadata API.
(() => {
  'use strict';
  const FILMS = [
    { id: 'big-buck-bunny', title: 'Big Buck Bunny', year: 2008, genres: ['Comedy'], about: 'A gentle giant of a rabbit finally loses patience with three rodents who enjoy tormenting smaller animals.',
      parts: [{ item: 'BigBuckBunny_124', hls: 'https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8' }] },
    { id: 'sintel', title: 'Sintel', year: 2010, genres: ['Fantasy', 'Adventure'], about: 'A young woman crosses mountains and deserts in search of the small dragon she once nursed back to health.',
      parts: [{ item: 'Sintel' }] },
    { id: 'caminandes', title: 'Caminandes', year: 2013, genres: ['Comedy'], about: 'Koro the llama takes on a road, a fence and a very determined penguin in the wilds of Patagonia.',
      parts: [{ item: 'Caminandes1LlamaDrama', title: 'Llama Drama' }, { item: 'Caminandes2GranDillama', title: 'Gran Dillama' }, { item: 'CaminandesLlamigos', title: 'Llamigos' }] },
    { id: 'tears-of-steel', title: 'Tears of Steel', year: 2012, genres: ['Sci-Fi', 'Action'], about: 'Warriors and scientists gather in Amsterdam to stage an old memory and stop an uprising of machines.',
      parts: [{ item: 'Tears-of-Steel', hls: 'https://demo.unified-streaming.com/k8s/features/stable/video/tears-of-steel/tears-of-steel.ism/.m3u8' }] },
    { id: 'cosmos-laundromat', title: 'Cosmos Laundromat', year: 2015, genres: ['Drama', 'Fantasy'], about: 'On a desolate island, a despondent sheep named Franck meets a salesman who offers him more lives than he bargained for.',
      parts: [{ item: 'CosmosLaundromatFirstCycle', title: 'First Cycle' }] },
    { id: 'sprite-fright', title: 'Sprite Fright', year: 2021, genres: ['Comedy', 'Horror'], about: 'Rowdy teenagers on a trip to an isolated forest find that its peaceful mushroom creatures have limits.',
      parts: [{ item: 'sprite-fright' }] },
    { id: 'spring', title: 'Spring', year: 2019, genres: ['Fantasy'], about: 'A shepherd girl and her dog face ancient spirits to continue the cycle of life.',
      parts: [{ item: 'spring_blenderopenmovie' }] },
    { id: 'coffee-run', title: 'Coffee Run', year: 2020, genres: ['Comedy', 'Romance'], about: 'Fuelled by caffeine, a young woman runs through the bittersweet memories of a past relationship.',
      parts: [{ item: 'coffee-run' }] },
    { id: 'agent-327', title: 'Agent 327: Operation Barbershop', year: 2017, genres: ['Action', 'Comedy'], about: 'A secret agent investigates a suspicious barbershop in Amsterdam and gets a closer shave than planned.',
      parts: [{ item: 'agent327operationbarbershop' }] },
    { id: 'elephants-dream', title: 'Elephants Dream', year: 2006, genres: ['Sci-Fi'], about: 'Two men explore a strange, endless machine and disagree about what it is.',
      parts: [{ item: 'ElephantsDream' }] },
    { id: 'wing-it', title: 'Wing It!', year: 2023, genres: ['Comedy', 'Adventure'], about: 'A cautious engineer cat and an impulsive dog test their homemade spaceship.',
      parts: [{ item: 'wing_it' }] },
    { id: 'hero', title: 'Hero', year: 2018, genres: ['Fantasy', 'Action'], about: 'A small hand-drawn hero sets out on a very large adventure.',
      parts: [{ item: 'hero_20260106' }] }
  ];

  const film = ref => {
    const id = String(ref).split('/')[0];
    const found = FILMS.find(f => f.id === id);
    if (!found) throw new Error('This film is no longer in the collection.');
    return found;
  };
  const poster = item => 'https://archive.org/services/img/' + item;
  const card = f => ({ id: f.id, href: f.id, title: f.title, image: poster(f.parts[0].item), year: f.year, genres: f.genres,
    description: f.about, format: f.parts.length > 1 ? 'Series' : 'Movie', subAvailable: true, dubAvailable: false });

  async function files(item) {
    const response = await fetchv2('https://archive.org/metadata/' + encodeURIComponent(item));
    if (!response.ok) throw new Error('The Internet Archive answered with ' + (response.status || 'a connection error') + '.');
    const data = await response.json();
    return Array.isArray(data.files) ? data.files : [];
  }
  const address = (item, name) => 'https://archive.org/download/' + item + '/' + name.split('/').map(encodeURIComponent).join('/');

  Object.assign(globalThis, {
    async searchResults(query) {
      const words = String(query || '').toLowerCase().split(/\s+/).filter(Boolean);
      return FILMS.filter(f => words.every(w => (f.title + ' blender ' + f.genres.join(' ')).toLowerCase().includes(w))).map(card);
    },
    async extractDetails(ref) { return card(film(ref)); },
    async extractEpisodes(ref) {
      const f = film(ref);
      return f.parts.map((part, i) => ({ id: f.id + '/' + (i + 1), href: f.id + '/' + (i + 1), number: i + 1, title: part.title || 'Full film',
        image: poster(part.item), subAvailable: true, dubAvailable: false }));
    },
    async extractStreamUrl(ref) {
      const part = film(ref).parts[Number(String(ref).split('/')[1] || 1) - 1];
      if (!part) throw new Error('This episode is no longer in the collection.');
      let list = [], problem = null;
      try { list = await files(part.item); } catch (error) { problem = error; }
      const seen = new Set();
      const streams = list.filter(f => /\.(mp4|m4v)$/i.test(f.name))
        .sort((a, b) => Number(b.height || 0) - Number(a.height || 0) || Number(b.size || 0) - Number(a.size || 0))
        .filter(f => !seen.has(f.height) && seen.add(f.height))
        .map(f => ({ label: f.height ? f.height + 'p' : 'Original', url: address(part.item, f.name), type: 'mp4' }));
      if (part.hls) streams.unshift({ label: 'Auto', url: part.hls, type: 'hls' });
      if (!streams.length) throw problem || new Error('No playable file was found for this film.');
      const subtitles = list.filter(f => /\.(vtt|srt)$/i.test(f.name)).slice(0, 12)
        .map(f => ({ url: address(part.item, f.name), label: f.name.replace(/^.*\//, '').replace(/\.\w+$/, ''), kind: 'subtitles' }));
      return { url: streams[0].url, streamType: streams[0].type, streams, subtitles, headers: {}, isLive: false };
    },
    async discoveryHome() {
      return { sections: [
        { id: 'films', title: 'Open films', style: 'poster', items: FILMS.map(card) },
        { id: 'comedy', title: 'Comedies', style: 'poster', items: FILMS.filter(f => f.genres.includes('Comedy')).map(card) }
      ] };
    },
    async discoveryFeed(id, page) {
      const all = id === 'comedy' ? FILMS.filter(f => f.genres.includes('Comedy')) : FILMS;
      return { items: page > 1 ? [] : all.map(card), page, hasMore: false };
    }
  });
})();
