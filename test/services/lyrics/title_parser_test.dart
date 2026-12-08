import 'package:flutter_test/flutter_test.dart';
import 'package:woolytube/services/lyrics/title_parser.dart';

void main() {
  group('parseSongTitle', () {
    void expectParse(
      String title, {
      String? artist,
      required String song,
      bool swappable = false,
      bool nightcore = false,
    }) {
      final query = parseSongTitle(title);
      expect(query.artist, artist, reason: 'artist of "$title"');
      expect(query.title, song, reason: 'title of "$title"');
      expect(query.swappable, swappable, reason: 'swappable "$title"');
      expect(query.nightcore, nightcore, reason: 'nightcore "$title"');
    }

    test('splits "Artist - Title" and drops noise', () {
      expectParse(
        'Coldplay - Viva La Vida (Official Video)',
        artist: 'Coldplay',
        song: 'Viva La Vida',
        swappable: true,
      );
      expectParse(
        'Men At Work - Down Under (Official HD Video)',
        artist: 'Men At Work',
        song: 'Down Under',
        swappable: true,
      );
      expectParse(
        'Pet Shop Boys - Go West (Official Video) [HD REMASTERED]',
        artist: 'Pet Shop Boys',
        song: 'Go West',
        swappable: true,
      );
      expectParse(
        'Miley Cyrus - Midnight Sky (Lyrics)',
        artist: 'Miley Cyrus',
        song: 'Midnight Sky',
        swappable: true,
      );
    });

    test('drops featured artists', () {
      expectParse(
        'Two Steps From Hell - Impossible (feat. Merethe Soltvedt)',
        artist: 'Two Steps From Hell',
        song: 'Impossible',
        swappable: true,
      );
      expectParse(
        'Taio Cruz - Hangover (Official Video) ft. Flo Rida',
        artist: 'Taio Cruz',
        song: 'Hangover',
        swappable: true,
      );
      expectParse(
        'S3RL Feat. Sara - Will To Be (Lyrics)',
        artist: 'S3RL',
        song: 'Will To Be',
        swappable: true,
      );
    });

    test('keeps the pair swappable when the title comes first', () {
      expectParse(
        'In The End [Official HD Music Video] - Linkin Park',
        artist: 'In The End',
        song: 'Linkin Park',
        swappable: true,
      );
    });

    test('drops genre and channel parts', () {
      expectParse(
        'DEAF KEV - Invincible | Glitch Hop | NCS - Copyright Free Music',
        artist: 'DEAF KEV',
        song: 'Invincible',
        swappable: true,
      );
      expectParse(
        'Chaos | Trance - Soldier',
        artist: 'Chaos',
        song: 'Soldier',
        swappable: true,
      );
      expectParse(
        '[Glitch Hop] - OMFG - Hello',
        artist: 'OMFG',
        song: 'Hello',
        swappable: true,
      );
      expectParse(
        'Warriyo - Mortals (feat. Laura Brehm) | Future Trap | NCS - '
        'Copyright Free Music',
        artist: 'Warriyo',
        song: 'Mortals',
        swappable: true,
      );
    });

    test('detects nightcore and takes the bracket artist', () {
      expectParse(
        'Nightcore - This Mess [Shinzo]',
        artist: 'Shinzo',
        song: 'This Mess',
        nightcore: true,
      );
      expectParse(
        '[Nightcore] - Good Time {Owl City & Carly Rae Jepsen}',
        artist: 'Owl City & Carly Rae Jepsen',
        song: 'Good Time',
        nightcore: true,
      );
      expectParse(
        'Nightcore - Infinity - (Desmeon & Kalidrium / Lyrics)',
        artist: 'Desmeon & Kalidrium',
        song: 'Infinity',
        nightcore: true,
      );
      expectParse(
        'Nightcore - Rockefeller Street',
        song: 'Rockefeller Street',
        nightcore: true,
      );
      expectParse(
        'Nightcore → Savages (lyrics)',
        song: 'Savages',
        nightcore: true,
      );
      expectParse('Loreley {Nightcore}', song: 'Loreley', nightcore: true);
      expectParse('「Nightcore」→ Bone Dry', song: 'Bone Dry', nightcore: true);
      expectParse(
        'Nightcore - Into The Sky [NEW NIGHTCORE SONG!]',
        song: 'Into The Sky',
        nightcore: true,
      );
      expectParse(
        'Nightcore – NEFFEX - Careless (Lyrics)',
        artist: 'NEFFEX',
        song: 'Careless',
        swappable: true,
        nightcore: true,
      );
    });

    test('reads quoted and Japanese-quoted titles', () {
      expectParse(
        'Escape the Fate - "One For The Money"',
        artist: 'Escape the Fate',
        song: 'One For The Money',
      );
      expectParse(
        'Song About Minecraft Animation "Hacker" by MC Jams',
        artist: 'MC Jams',
        song: 'Hacker',
      );
      // A quoted nickname inside a name is not the title.
      expectParse(
        'OFFICIAL Somewhere over the Rainbow - Israel "IZ" Kamakawiwoʻole',
        artist: 'OFFICIAL Somewhere over the Rainbow',
        song: 'Israel IZ Kamakawiwoʻole',
        swappable: true,
      );
      expectParse(
        '"Weird Al" Yankovic - Amish Paradise',
        artist: 'Weird Al Yankovic',
        song: 'Amish Paradise',
        swappable: true,
      );
      expectParse(
        'Tonikaku Kawaii Opening Song Full『Koi no Uta』by Yunomi',
        artist: 'Yunomi',
        song: 'Koi no Uta',
      );
    });

    test('a quoted title after a separator keeps trailing words out', () {
      for (final (raw, artist, song) in [
        (
          'Metallica - "Enter Sandman" Live at Wembley',
          'Metallica',
          'Enter Sandman',
        ),
        ('Pearl Jam - "Black" MTV Unplugged', 'Pearl Jam', 'Black'),
        (
          'Taylor Swift - "Love Story" Taylor\'s Version',
          'Taylor Swift',
          'Love Story',
        ),
        (
          'Weird Al Yankovic - "Amish Paradise" Parody of Gangstas Paradise',
          'Weird Al Yankovic',
          'Amish Paradise',
        ),
      ]) {
        final query = parseSongTitle(raw);
        expect(query.title, song, reason: 'title of "$raw"');
        expect(query.artist, artist, reason: 'artist of "$raw"');
      }
    });

    test('reads "Title by Artist"', () {
      expectParse(
        '145 (Poodles) by Jake Chudnow [HD]',
        artist: 'Jake Chudnow',
        song: '145',
      );
      expectParse(
        'Again (FMAB op synthwave/80s cyberpunk remix) by Astrophysics',
        artist: 'Astrophysics',
        song: 'Again',
      );
    });

    test('keeps Hungarian titles and accents', () {
      expectParse(
        'Elefánt - Plüss',
        artist: 'Elefánt',
        song: 'Plüss',
        swappable: true,
      );
      expectParse(
        'Beatrice - Azok a boldog szép napok',
        artist: 'Beatrice',
        song: 'Azok a boldog szép napok',
        swappable: true,
      );
      expectParse(
        'Creedence Clearwater Revival: Have You Ever Seen The Rain?',
        artist: 'Creedence Clearwater Revival',
        song: 'Have You Ever Seen The Rain?',
        swappable: true,
      );
    });

    test('anime uploads name the show before the artist', () {
      final query = parseSongTitle(
        'One Punch Man Season 2 OP Full - JAM Project - Seijaku no Apostle',
      );
      expect(query.artist, 'JAM Project');
      expect(query.title, 'Seijaku no Apostle');

      final show = parseSongTitle(
        'Food Wars! Shokugeki no Soma OPENING 1 | Kibō no Uta (HD)',
      );
      expect(show.artist, isNull);
      expect(show.title, 'Kibō no Uta');
      expect(show.contextWord, 'Food Wars! Shokugeki');

      final ending = parseSongTitle(
        'Clannad Ending [Dango Daikazoku] Full Song with Lyrics',
      );
      expect(ending.title, 'Dango Daikazoku');
    });

    test('three parts offer the other readings', () {
      final query = parseSongTitle(
        'Folk/Adventure Music - Vindsvept - Through the Woods we Ran',
      );
      expect(
        query.alternatives,
        contains(('Vindsvept', 'Through the Woods we Ran')),
      );
    });

    test('an AMV naming its song in brackets', () {
      final query = parseSongTitle(
        'Taiho Shichau zo AMV (Cheri Cheri Lady - Modern Talking)',
      );
      expect(
        query.alternatives,
        contains(('Cheri Cheri Lady', 'Modern Talking')),
      );
    });

    test('drops trailing noise words one at a time', () {
      expectParse(
        'Oliver Onions - Flying Through The Air + LYRICS!',
        artist: 'Oliver Onions',
        song: 'Flying Through The Air',
        swappable: true,
      );
      expectParse(
        'Sawano Hiroyuki - aLIEz Full Lyrics HD',
        artist: 'Sawano Hiroyuki',
        song: 'aLIEz',
        swappable: true,
      );
      expectParse(
        'Nanatsu no taizai Opening 1 FULL',
        song: 'Nanatsu no taizai Opening 1',
      );
    });

    test('drops a version named after the title', () {
      expectParse('Popcorn Remix [HD]', song: 'Popcorn');
      expectParse(
        'Undertale Shop Theme Trap Remix',
        song: 'Undertale Shop Theme',
      );
      expectParse('Frieren OST — Zoltraak Extended Ver.', song: 'Zoltraak');
      expectParse('Skyrim Piano Cover', song: 'Skyrim');
      expectParse(
        'Taylor Swift - Love Story Taylor\'s Version',
        artist: 'Taylor Swift',
        song: 'Love Story',
        swappable: true,
      );
      expectParse(
        'Taylor Swift - Love Story (Taylor\'s Version)',
        artist: 'Taylor Swift',
        song: 'Love Story',
        swappable: true,
      );
      // A title that is only the word stays.
      expectParse('Remix', song: 'Remix');
      // "Cover" and "Ver" without a kind of version are words of the title.
      expectParse('Te Quiero Ver', song: 'Te Quiero Ver');
      expectParse(
        'The Killers - Run for Cover',
        artist: 'The Killers',
        song: 'Run for Cover',
        swappable: true,
      );
    });

    test('an unclosed bracket in a video title keeps its words', () {
      expectParse(
        'Linkin Park - (Numb',
        artist: 'Linkin Park',
        song: 'Numb',
        swappable: true,
      );
    });

    test('drops track numbers but not numbers in titles', () {
      expectParse(
        '30Y - 07 Mecseki sétányok (Városember)',
        artist: '30Y',
        song: 'Mecseki sétányok',
        swappable: true,
      );
      expectParse(
        '4.The End Is Where We Begin',
        song: 'The End Is Where We Begin',
      );
      expectParse('Season 01.Pokémon Theme', song: 'Pokémon Theme');
      expectParse(
        'NENA | 99 Luftballons [1983] [Offizielles HD Musikvideo]',
        artist: 'NENA',
        song: '99 Luftballons',
        swappable: true,
      );
      expectParse(
        'Lukas Graham - 7 Years [Official Music Video]',
        artist: 'Lukas Graham',
        song: '7 Years',
        swappable: true,
      );
    });

    test('a eurobeat title in lenticular brackets comes before the artist', () {
      expectParse(
        '2.【SHADOWS IN THE NIGHT】Princess F',
        artist: 'Princess F',
        song: 'SHADOWS IN THE NIGHT',
      );
      // Other brackets before a title only offer that reading.
      final query = parseSongTitle('[Mai Hime] Mezame');
      expect(query.artist, isNull);
      expect(query.title, 'Mezame');
      expect(query.alternatives, [('Mezame', 'Mai Hime')]);
    });

    test('a singer or tag in lenticular brackets stays out of the title', () {
      for (final (raw, song, bracket) in [
        ('【GUMI】Matryoshka', 'Matryoshka', 'GUMI'),
        ('【Hatsune Miku】Melt', 'Melt', 'Hatsune Miku'),
        ('【初音ミク】千本桜', '千本桜', '初音ミク'),
        ('【MMD】Gentleman', 'Gentleman', 'MMD'),
      ]) {
        final query = parseSongTitle(raw);
        expect(query.artist, isNull, reason: raw);
        expect(query.title, song, reason: raw);
        // The eurobeat reading is still tried.
        expect(query.alternatives, [(song, bracket)], reason: raw);
      }
      expectParse(
        '【LOVE ME TWICE】MILK&COFFEEA (Eurobeat)',
        artist: 'MILK&COFFEEA',
        song: 'LOVE ME TWICE',
      );
    });

    test('offers the readings of a bare hyphen and of "Song by"', () {
      expect(parseSongTitle('Kispál és a Borz-Ha az életben').alternatives, [
        ('Kispál és a Borz', 'Ha az életben'),
      ]);
      expect(
        parseSongTitle(
          'The Call - Elder Scrolls Song by Miracle Of Sound',
        ).alternatives,
        contains(('Miracle Of Sound', 'The Call')),
      );
    });

    test('metadata from the info file wins', () {
      final topic = parseSongTitle(
        'Oak & Ash & Thorn',
        meta: const VideoMeta(uploader: 'The Longest Johns - Topic'),
      );
      expect(topic.artist, 'The Longest Johns');
      expect(topic.artistSource, 'topic');

      final provided = parseSongTitle(
        'Carry on Wayward Son',
        meta: const VideoMeta(
          description:
              'Provided to YouTube by Epic\n\nCarry On Wayward Son · Kansas'
              '\n\nLeftoverture\n',
        ),
      );
      expect(provided.artist, 'Kansas');
      expect(provided.title, 'Carry On Wayward Son');

      final tagged = parseSongTitle(
        'some upload',
        meta: const VideoMeta(artist: 'Europe', track: 'The Final Countdown'),
      );
      expect(tagged.artist, 'Europe');
      expect(tagged.title, 'The Final Countdown');
      expect(tagged.swappable, isFalse);
    });

    test('a nightcore description names the original artist', () {
      final credit = parseSongTitle(
        'Nightcore - My Heart Beats Like A Drum',
        meta: const VideoMeta(
          description:
              'Nightcore By Me\n\nCredit goes to original artist of song ATC '
              'and picture creator \nMusic sample used from ATC',
        ),
      );
      expect(credit.artist, 'ATC');
      expect(credit.artistSource, 'description');

      final firstLine = parseSongTitle(
        'Nightcore - More Than You Know - (Lyrics)',
        meta: const VideoMeta(
          description:
              'Harddope, Halvorsen, LexMorris - More Than You Know\n\n'
              'Syrex Links: https://linktr.ee/SyrexYT',
        ),
      );
      expect(firstLine.artist, 'Harddope, Halvorsen, LexMorris');

      final labelled = parseSongTitle(
        'Nightcore - Log Horizon 2 - wonderful wonder world Yun*chi',
        meta: const VideoMeta(
          description:
              'Welcome to my channel\n\nsong : wonderful wonder world\n'
              'artist : yunchi\nanime : log horizon',
        ),
      );
      expect(labelled.alternatives.first, ('yunchi', 'wonderful wonder world'));
    });

    test('a description line naming the channel or the song is no artist', () {
      final channel = parseSongTitle(
        'Nightcore - Élan',
        meta: const VideoMeta(
          description: '♫ Nightcore - Élan\n►Lyrics : available in video',
        ),
      );
      expect(channel.artist, isNull);

      final titleFirst = parseSongTitle(
        'Nightcore - Burning Heart',
        meta: const VideoMeta(
          description: 'Music: Burning Heart - SVRCINA\nLyrics in the video',
        ),
      );
      expect(titleFirst.artist, 'SVRCINA');
      expect(titleFirst.title, 'Burning Heart');

      final braces = parseSongTitle(
        'Loreley {Nightcore}',
        meta: const VideoMeta(
          description: 'Song: Loreley - Blackmore\'s Night\nPicture: pixiv',
        ),
      );
      expect(braces.artist, 'Blackmore\'s Night');
      expect(braces.title, 'Loreley');
    });

    test('metadata titles lose their nightcore tag', () {
      final query = parseSongTitle(
        '7 Years and 50 Days (Nightcore)',
        meta: const VideoMeta(
          artist: 'Groove Coverage',
          track: '7 Years and 50 Days (Nightcore)',
        ),
      );
      expect(query.artist, 'Groove Coverage');
      expect(query.title, '7 Years and 50 Days');
      expect(query.nightcore, isTrue);
    });
  });

  group('descriptionArtist', () {
    test('reads the common credit lines', () {
      expect(
        descriptionArtist('Original Artist: Within Temptation')?.$1,
        'Within Temptation',
      );
      expect(descriptionArtist('♫Original Song: Nightwish - Nemo'), (
        'Nightwish',
        'Nemo',
      ));
      expect(descriptionArtist('Music: Alan Walker - Faded'), (
        'Alan Walker',
        'Faded',
      ));
      expect(descriptionArtist('Nightcore - Kasanova - I Remember\nmore'), (
        'Kasanova',
        'I Remember',
      ));
      expect(descriptionArtist('Artist ➼ Getter Jaani')?.$1, 'Getter Jaani');
      expect(descriptionArtist('Just a great song, enjoy!'), isNull);
      expect(
        descriptionArtist(
          '➥ Original Title: Rob Gasser & Laura Brehm - Vertigo',
        ),
        ('Rob Gasser & Laura Brehm', 'Vertigo'),
      );
      expect(
        descriptionArtist('►Original by: Diana Boncheva\nPicture: x')?.$1,
        'Diana Boncheva',
      );
    });

    test('reads "Song: Title - Artist" the right way round', () {
      expect(
        descriptionArtist(
          '● Song: Music Is My Saviour (Radio Edit) (Emfa Music) - '
          'S3RL | Mixie Moon',
          title: 'Music Is My Saviour',
        ),
        ('S3RL', 'Music Is My Saviour (Radio Edit) (Emfa Music)'),
      );
      expect(descriptionArtist('Music: Alan Walker - Faded', title: 'Faded'), (
        'Alan Walker',
        'Faded',
      ));
      expect(
        descriptionArtist(
          'Music: Battlefield - SVRCINA - Nightcore Remix by Nightcore Reality '
          'on Spotify:  https://open.spotify.com/album/x',
          title: 'Battlefield',
        )?.$1,
        'SVRCINA',
      );
      expect(
        descriptionArtist(
          'Nightcore - Heroes\nRequested by : someone\n\n\nBy: Måns Zelmerlöw',
          title: 'Heroes',
        )?.$1,
        'Måns Zelmerlöw',
      );
    });

    test('"Original Song:" may name only the artist', () {
      expect(
        descriptionArtist(
          'Nightcore - Force\nOriginal Song: Alan Walker\nCheck the links!',
          title: 'Force',
        ),
        ('Alan Walker', null),
      );
      expect(
        descriptionArtist(
          'Nightcore - Them Days\nOriginal Song: Blacklite District: '
          'https://youtu.be/x',
          title: 'Them Days',
        )?.$1,
        'Blacklite District',
      );
    });

    test('an artist with a film credit loses it', () {
      expect(
        descriptionArtist(
          'Song: Ellie Goulding (from Divergent) - Beating Heart',
        )?.$1,
        'Ellie Goulding',
      );
    });
  });

  group('parseChapterTitle', () {
    test('splits Shazam chapter titles on the em dash', () {
      final query = parseChapterTitle('Daft Punk — Get Lucky (Radio Edit)');
      expect(query.artist, 'Daft Punk');
      expect(query.title, 'Get Lucky');
      expect(query.swappable, isFalse);
      expect(query.artistSource, 'chapter');
    });

    test('a title-only chapter gets a context word from the file', () {
      final query = parseChapterTitle(
        'Born to Be a Winner',
        parentTitle: 'POKÉMON - All 20 theme songs with lyrics',
      );
      expect(query.artist, isNull);
      expect(query.title, 'Born to Be a Winner');
      expect(query.contextWord, 'POKÉMON');
    });

    test('YouTube chapters may name the artist', () {
      final query = parseChapterTitle(
        'Avicii - Levels',
        parentTitle: 'Best of 2011 mix',
      );
      expect(query.artist, 'Avicii');
      expect(query.title, 'Levels');
    });

    test('a numbered chapter is a track of the artist the file names', () {
      final compilation = parseChapterTitle(
        '2. Archangel',
        parentTitle:
            '🔥Two Steps From Hell & Thomas Bergersen - 36 Tracks Best of All '
            'time',
      );
      expect(compilation.artist, 'Two Steps From Hell & Thomas Bergersen');
      expect(compilation.title, 'Archangel');
      expect(compilation.artistSource, 'album');
      // "36 Tracks Best of All time" names no artist.
      expect(compilation.alternatives, isEmpty);

      final album = parseChapterTitle(
        '3. A Fistful O’ Roses',
        parentTitle: 'Sleepin\' Rough  - The Rumjacks - (FULL ALBUM) - 2016',
      );
      expect(album.artist, 'Sleepin\' Rough');
      expect(album.alternatives, [('The Rumjacks', 'A Fistful O’ Roses')]);

      final dashed = parseChapterTitle(
        '2 - One Step Closer',
        parentTitle:
            'Linkin Park - Hybrid Theory {Deluxe Edition} [Full Album]',
      );
      expect(dashed.artist, 'Linkin Park');
      expect(dashed.title, 'One Step Closer');

      final cut = parseChapterTitle(
        '07. Becalmed (Concertina',
        parentTitle:
            'SEA OF THIEVES - Full Soundtrack OST - Music by Robin Beanland',
      );
      expect(cut.title, 'Becalmed');
      final bonus = parseChapterTitle(
        '13 - High Voltage (Bonus Track',
        parentTitle:
            'Linkin Park - Hybrid Theory {Deluxe Edition} [Full Album]',
      );
      expect(bonus.title, 'High Voltage');
    });

    test('a numbered chapter of a compilation takes no artist from it', () {
      for (final parentTitle in [
        'Best of Eurobeat 2023 - Non Stop Mix',
        'Gaming Music Mix 2024 | Best of EDM',
        'Top 10 Songs - Various Artists',
        'Anime Openings Compilation - Part 2',
        'Guitar Hero 3 - All Songs',
        'Various Artists - Summer Hits',
      ]) {
        final query = parseChapterTitle('1. Deja Vu', parentTitle: parentTitle);
        expect(query.artist, isNull, reason: parentTitle);
        expect(query.artistSource, isNull, reason: parentTitle);
        expect(query.title, 'Deja Vu', reason: parentTitle);
        expect(query.alternatives, isEmpty, reason: parentTitle);
      }
    });

    test('an unnumbered chapter keeps only the context word', () {
      final query = parseChapterTitle(
        'Archangel',
        parentTitle:
            'Two Steps From Hell & Thomas Bergersen - 36 Tracks Best of All time',
      );
      expect(query.artist, isNull);
      expect(query.contextWord, isNotNull);
    });
  });

  group('similarity', () {
    test('textSimilarity folds case, accents and brackets', () {
      expect(textSimilarity('Mielőtt elmegyek', 'Mielott Elmegyek'), 1);
      expect(textSimilarity('Crush (Extended Mix)', 'Crush'), 1);
      expect(textSimilarity('The Final Countdown', 'Final Countdown'), 1);
      expect(textSimilarity('Lonely', 'Never Be Lonely'), lessThan(0.75));
      expect(textSimilarity('Heaven', 'Hello'), lessThan(0.75));
    });

    test('artistSimilarity matches one of several artists', () {
      expect(artistSimilarity('Owl City & Carly Rae Jepsen', 'Owl City'), 1);
      expect(artistSimilarity('Yun*chi', 'yunchi'), 1);
      expect(
        artistSimilarity('T & Sugah x NCT', 't  sugah'),
        greaterThanOrEqualTo(0.9),
      );
      expect(artistSimilarity('Billie Marten', 'EVRLST'), lessThan(0.6));
    });
  });
}
