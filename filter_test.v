module main

import os

const test_mixes = [
	Mix{
		id:       '3fa9c2d1'
		grouping: 'Colorcast'
		track:    '291'
		artist:   'Sound Quelle'
		title:    'Colorcast 291'
		date:     '2026'
		genre:    'Melodic Progressive'
		minutes:  56
		listened: '2026-10-18'
		path:     '/mixes/a.mp3'
	},
	Mix{
		track:   '697'
		artist:  'Above & Beyond'
		title:   'Group Therapy 697'
		album:   'www.topdjmixes.com'
		date:    '2026'
		genre:   'Trance'
		minutes: 120
		path:    '/mixes/b.mp3'
	},
	Mix{
		track:   '1/12'
		artist:  'Sophie Sugar'
		title:   '2010-05-07 Symphony #10'
		date:    '2010-05-07'
		genre:   'Mixes/Symphony'
		minutes: 60
		tracks:  '13'
		path:    '/mixes/c.mp3'
	},
	Mix{
		artist:  'Sophie Sugar'
		title:   'Symphony (Live)'
		date:    '2012-08'
		minutes: 61
		path:    '/mixes/d.mp3'
	},
]

// matching returns the paths (without the directory and extension) of the test
// mixes that match the filter.
fn matching(filter string) !string {
	f := parse_filter(filter.split(' '), mix_filter)!
	mut names := []string{}
	for mix in test_mixes {
		if f.matches(mix) {
			names << mix.path.all_after_last('/').all_before('.')
		}
	}
	return names.join('')
}

fn test_filter_matches() {
	for filter, expected in {
		// No filter is everything.
		'':                                                     'abcd'
		// Exact.
		'id:3fa9c2d1':                                          'a'
		'id:3FA9C2D1 or id:nope':                               'a'
		'grouping:colorcast':                                   'a'
		'grouping:color':                                       ''
		'artist:"sophie sugar"':                                'cd'
		'artist:"Above & Beyond"':                              'b'
		'grouping!:colorcast':                                  'bcd'
		// Contains.
		'title~symphony':                                       'cd'
		'title~"(live)"':                                       'd'
		'genre!~trance':                                        'acd'
		'path~b.mp3':                                           'b'
		// No value.
		'grouping:':                                            'bcd'
		'listened:':                                            'bcd'
		'listened!:':                                           'a'
		'genre:':                                               'd'
		// A date is the whole period.
		'date:2026':                                            'ab'
		'date:2010':                                            'c'
		'date:2010-05':                                         'c'
		'date:2010-05-07':                                      'c'
		'date:2010-06':                                         ''
		'date:2012-08-01':                                      ''
		'date!:2026':                                           'cd'
		'listened:2026-10':                                     'a'
		// Ranges.
		'date:2010..2012':                                      'cd'
		'date:2010-06..2012':                                   'd'
		'date:2011..':                                          'abd'
		'date:..2012-07':                                       'c'
		'listened:..2026-10':                                   'a'
		'listened:2026-11..':                                   ''
		'track:290..299':                                       'a'
		'track:1':                                              'c'
		'track:001':                                            'c'
		'track:..500':                                          'ac'
		'duration:1:00':                                        'c'
		'duration:60':                                          'c'
		'duration:1:00..1:30':                                  'cd'
		'duration:2:00..':                                      'b'
		'duration~0:5':                                         'a'
		// Comparisons.
		'date>2010':                                            'abd'
		'date>=2010':                                           'abcd'
		'date>2012-07':                                         'abd'
		'date>2012-08':                                         'ab'
		'date>=2012-08':                                        'abd'
		'date<2026':                                            'cd'
		'date<=2026':                                           'abcd'
		'date<2012-08':                                         'c'
		'date<=2012-08':                                        'cd'
		'date<2010-05-07':                                      ''
		'date<=2010-05-07':                                     'c'
		'listened>2026-09':                                     'a'
		'listened<2026':                                        ''
		'track>291':                                            'b'
		'track>=291':                                           'ab'
		'track<291':                                            'c'
		'track<=1':                                             'c'
		'track<0':                                              ''
		'duration>1:00':                                        'bd'
		'duration>=60':                                         'bcd'
		'duration<1:00':                                        'a'
		'date>=2010 date<2026':                                 'cd'
		'tracks:13':                                            'c'
		'tracks>=10':                                           'c'
		'tracks<10':                                            ''
		'tracks:':                                              'abd'
		'tracks!:':                                             'c'
		// Words are in any of the text fields.
		'sophie':                                               'cd'
		'2026':                                                 'ab'
		'sophie live':                                          'd'
		'"sophie sugar"':                                       'cd'
		'"or"':                                                 'a'
		// Boolean.
		'date:2026 genre~trance':                               'b'
		'date:2026 and genre~trance':                           'b'
		'date:2010 or genre~trance':                            'bc'
		'not date:2026':                                        'cd'
		'not not date:2026':                                    'ab'
		'date:2026 or date:2010 title~symphony':                'abc'
		'(date:2026 or date:2010) title~symphony':              'c'
		'artist~sophie not (title~live or date:2010)':          ''
		'artist~sophie not (title~nope or date:2010)':          'd'
		'NOT (grouping: OR listened:)':                         'a'
		'grouping:colorcast (listened: or listened:..2026-10)': 'a'
	} {
		assert matching(filter)! == expected, filter
	}
}

fn test_filter_errors() {
	for filter, expected in {
		'date=2026':        'use date: for an exact match, not date='
		'date!=2026':       'use date!: for an exact match, not date!='
		'nope:1':           'unknown field "nope"'
		'date:tomorrow':    '"tomorrow" is not a date'
		'date:2026-1':      '"2026-1" is not a date'
		'date:2010..x':     '"x" is not a date'
		'date:..':          'date:.. needs a value'
		'track:one':        '"one" is not a number'
		'duration:1:5':     '"1:5" is not a duration'
		'artist>b':         '> can not be used with artist'
		'date>':            'date> needs a single value'
		'date>=2010..2012': 'date>= needs a single value'
		'track<x':          '"x" is not a number'
		'artist:"sophie':   'missing closing "'
		'(date:2026':       'missing ")"'
		'date:2026)':       'unexpected ")"'
		'()':               'unexpected ")"'
		'date:2026 or':     'the filter is incomplete'
		'not':              'the filter is incomplete'
		'or date:2026':     'unexpected "or"'
	} {
		if result := matching(filter) {
			assert false, '${filter} did not fail: ${result}'
		} else {
			assert err.msg().contains(expected), '${filter}: ${err.msg()}'
		}
	}
}

fn test_track_filter() {
	tracks := [
		Track{
			id:     'aaaa0001'
			artist: 'Yenn'
			title:  'Monzen'
			mixes:  2
		},
		Track{
			id:      'aaaa0002'
			artist:  'Joel Gershom'
			title:   'Purple Sunset'
			version: 'Dallaz Project Remix'
			mixes:   1
		},
		Track{
			id:    'aaaa0003'
			title: 'Symphony Intro'
		},
	]
	for query, expected in {
		'':                    '123'
		'id:aaaa0002':         '2'
		'id:aaaa':             ''
		'artist:yenn':         '1'
		'artist~e':            '12'
		'artist:':             '3'
		'title~sunset':        '2'
		'mixes:0':             '3'
		'mixes>=1':            '12'
		'mixes:2..':           '1'
		'sy':                  '3'
		'yenn or title~intro': '13'
		'not artist:yenn':     '23'
		'version~remix':       '2'
		'version:':            '13'
		'dallaz':              '2'
	} {
		filter := parse_filter([query], track_filter)!
		assert tracks.filter(filter.matches(it)).map(it.id[7..]).join('') == expected, query
	}

	if _ := parse_filter(['length:5:00'], track_filter) {
		assert false
	} else {
		assert err.msg().contains('unknown field "length", the fields are: id, artist, title, version, mixes')
	}
}

fn test_filter_term() {
	assert filter_term(mix_filter, 'artist', 'Tiesto')? == 'artist:Tiesto'
	assert filter_term(mix_filter, 'artist', 'Above & Beyond')? == 'artist:"Above & Beyond"'
	assert filter_term(mix_filter, 'title', 'Symphony(Live)')? == 'title:"Symphony(Live)"'
	assert filter_term(mix_filter, 'date', '2010-05-07')? == 'date:2010-05-07'
	assert filter_term(mix_filter, 'date', '2026')? == 'date:2026'
	assert filter_term(mix_filter, 'genre', '') == none
	assert filter_term(mix_filter, 'title', 'The "Best" Mix') == none
	assert filter_term(mix_filter, 'date', 'last year') == none
	// A name that looks like a date is only a date where the field is one.
	assert filter_term(artist_filter, 'name', 'last year')? == 'name:"last year"'

	// What a link makes can be parsed, and it matches the mix it's from.
	for mix in test_mixes {
		for field in ['grouping', 'artist', 'title', 'date', 'genre'] {
			term := filter_term(mix_filter, field, mix.field(field)) or { continue }
			assert parse_filter([term], mix_filter)!.matches(mix), term
		}
	}
}

fn test_link() {
	_, none_yet := mixes_page.at('/mixes').start('')!
	assert none_yet.link('artist', 'Tiesto') == '<a href="/mixes?q=artist%3ATiesto" title="artist:Tiesto">Tiesto</a>'
	assert none_yet.link('title', 'a "b" <c>') == 'a &#34;b&#34; &lt;c&gt;'

	_, year := mixes_page.at('/mixes').start(' date:2026 ')!
	assert year.link('artist', 'A & B').contains('href="/mixes?q=date%3A2026+artist%3A%22A+%26+B%22"')
	assert year.link('genre', '') == ''

	// An "or" needs parentheses for the term to apply to all of it.
	_, either := mixes_page.at('/mixes').start('trance or house')!
	assert either.link('genre', 'Trance').contains('href="/mixes?q=%28trance+or+house%29+genre%3ATrance"')

	// The term is only added once.
	_, both := mixes_page.at('/mixes').start('date:2026 artist:Tiesto')!
	assert both.link('artist', 'Tiesto').contains('href="/mixes?q=date%3A2026+artist%3ATiesto"')

	// The links of a page go to that page.
	_, tracks := tracks_page.at('/tracks').start('mixes>1')!
	assert tracks.link('title', 'Symphony #10').contains('href="/tracks?q=mixes%3E1+title%3A%22Symphony+%2310%22"')
	_, artists := artists_page.at('/artists').start('')!
	assert artists.link('name', 'Yenn').contains('href="/artists?q=name%3AYenn"')
}

fn test_count_link() {
	assert count_link(mixes_page.at('/mixes'), 'artist', 'Aly & Fila', 8) == '<a href="/mixes?q=artist%3A%22Aly+%26+Fila%22" title="artist:&#34;Aly &amp; Fila&#34;">8</a>'
	assert count_link(tracks_page.at('/tracks'), 'artist', 'Yenn', 1).contains('href="/tracks?q=artist%3AYenn"')
	assert count_link(tracks_page.at('/tracks'), 'artist', 'Yenn', 0) == '0'
	assert count_link(mixes_page.at('/mixes'), 'artist', 'The "Best"', 2) == '2'
}

fn test_pages() {
	mut views := []View{}
	mut counts := map[string]int{}
	for i, kind in view_kinds {
		views << View{
			id:      'id${i}'
			kind:    kind
			name:    kind.capitalize()
			order:   i + 1
			is_main: kind == main_kind
		}
		counts['id${i}'] = 10 + i
	}
	tabs := Tabs{
		views:  views
		counts: counts
	}
	for i, view in views {
		page := (page_of_kind(view.kind) or { panic('no page') }).at(view.path())
		content := tabs.render(page, view, '', '', ['<tr></tr>'])
		assert content.contains('<div class="current"><a href="/views/id${i}">${view.name} <span>(${10 + i})</span></a><details class="menu">')
		assert content.contains('\n<a href="/views/id2">Artists <span>(12)</span></a>') == (view.kind != 'artists')
		// The menu that adds a tab has every type.
		assert content.contains('<form method="post" action="/views">')
		assert content.contains('<button class="item" type="submit" name="type" value="${view.kind}">${view.name}</button>')
		// The menu of the tab.
		assert content.contains('action="/views/id${i}/rename" data-name="${view.name}"')
		assert content.count('<details class="menu">') == 1
		assert content.contains('formaction="/views/id${i}/save"')
		assert content.contains('<p class="status">1 ${page.noun}</p>')
		assert content.contains('<h1><a href="https://github.com/elliotchance/turnip">🫜 turnip</a></h1>')
		assert content.contains('<title>${view.name} - turnip</title>')
		// The main tab can't be made the main one, and any of them can be removed.
		assert content.contains('action="/views/id${i}/main"') == !view.is_main
		assert content.contains('<span class="item">Main tab</span>') == view.is_main
		assert content.contains('action="/views/id${i}/remove"')
		// The filter of the view is not one to clear.
		assert !content.contains('class="clear"')
		// Without the counts, such as when the database can't be read.
		problem := Tabs{
			views: views
		}.render(page, view, 'x', 'bad filter', [])
		assert problem.contains('<p class="problem">bad filter</p>')
		assert problem.contains('\n<a href="/views/id3">Mixes</a>') == (view.kind != 'mixes')
		assert problem.contains('<a class="clear" href="/views/id${i}">Clear</a>')
		// Every example is a filter of its page.
		parse_filter([page.example], page.schema)!
	}
}

fn test_view_with_a_filter() {
	view := View{
		id:      'abc'
		kind:    'mixes'
		name:    'This "year"'
		query:   'date:2026'
		is_main: true
	}
	tabs := Tabs{
		views: [view]
	}
	page := mixes_page.at(view.path())

	saved := tabs.render(page, view, 'date:2026', '', [])
	assert saved.contains('<div class="current"><a href="/views/abc">This &#34;year&#34;</a>')
	assert saved.contains('data-name="This &#34;year&#34;"')
	assert saved.contains('<p class="status">0 mixes match</p>')
	assert !saved.contains('class="clear"')
	// The only tab can't be removed.
	assert !saved.contains('/remove')

	changed := tabs.render(page, view, 'date:2026 genre~trance', '', [])
	assert changed.contains('<a class="clear" href="/views/abc">Reset</a>')
	assert changed.contains('value="date:2026 genre~trance"')
}

fn test_views() {
	path := os.join_path(os.temp_dir(), 'turnip_views_test_${os.getpid()}.turnip')
	os.rm(path) or {}
	defer {
		for file in os.glob('${path}*') or { [] } {
			os.rm(file) or {}
		}
	}
	init_db(path)!

	// A new database has a view of everything for each kind, and mixes is the
	// main one.
	views := find_views(path)!
	assert views.map(it.kind) == view_kinds
	assert views.map(it.name) == ['Genres', 'Groupings', 'Artists', 'Mixes', 'Tracklists', 'Tracks']
	assert views.all(it.query == '')
	assert views.filter(it.is_main).map(it.kind) == ['mixes']
	assert (main_view(views) or { panic('no view') }).kind == 'mixes'
	assert views.all(it.path() == '/views/${it.id}' && it.id.len == file_id_len)

	// A view is added as the last tab.
	added := add_view(path, 'mixes', ' This year ', ' date:2026 ')!
	assert added.name == 'This year'
	assert added.query == 'date:2026'
	assert !added.is_main
	// Without a name it's the type, with a number when there is one already.
	assert add_view(path, 'tracks', '', '')!.name == 'Tracks 2'
	assert add_view(path, 'tracks', '', '')!.name == 'Tracks 3'
	assert find_views(path)!.map(it.name)#[-3..] == ['This year', 'Tracks 2', 'Tracks 3']
	assert new_view_name([], 'Mixes') == 'Mixes'

	rename_view(path, added.id, ' 2026 ')!
	save_view_query(path, added.id, ' genre~trance ')!
	changed := find_views(path)!.filter(it.id == added.id)[0]
	assert changed.name == '2026'
	assert changed.query == 'genre~trance'
	save_view_query(path, added.id, '')!
	assert find_views(path)!.filter(it.id == added.id)[0].query == ''
	if _ := rename_view(path, added.id, ' ') {
		assert false
	}
	if _ := rename_view(path, 'nothing', 'x') {
		assert false
	}
	// The filter has to be one of the type.
	if _ := save_view_query(path, added.id, 'mixes>1') {
		assert false
	}
	if _ := save_view_query(path, 'nothing', '') {
		assert false
	}
	save_view_query(path, added.id, 'date:2026')!
	for kind, query in {
		'albums': ''
		'mixes':  'nothing:1'
	} {
		if _ := add_view(path, kind, '', query) {
			assert false, kind
		}
	}

	// A link to a kind goes to its view of everything.
	assert (target_view(find_views(path)!, 'mixes') or { panic('no view') }).id == views[3].id
	assert (target_view([added], 'mixes') or { panic('no view') }).id == added.id
	if _ := target_view([added], 'tracks') {
		assert false
	}
	tabs := Tabs{
		views: find_views(path)!
	}
	assert tabs.page('mixes').path == views[3].path()
	assert count_link(Tabs{}.page('mixes'), 'artist', 'Yenn', 3) == '3'

	set_main_view(path, added.id)!
	assert find_views(path)!.filter(it.is_main).map(it.id) == [added.id]
	if _ := set_main_view(path, 'nothing') {
		assert false
	}

	// The first tab is the main one after the main one is removed.
	remove_view(path, added.id)!
	after := find_views(path)!
	assert after.len == 8
	assert after.filter(it.is_main).map(it.kind) == ['genres']
	if _ := remove_view(path, added.id) {
		assert false
	}

	// The only tab can't be removed.
	for view in after[1..] {
		remove_view(path, view.id)!
	}
	if _ := remove_view(path, after[0].id) {
		assert false
	}
	assert find_views(path)!.len == 1
}

fn test_artist_filter() {
	artists := [
		Artist{
			name:   'Sophie Sugar'
			mixes:  13
			tracks: 2
			notes:  'Hosts Symphony'
		},
		Artist{
			name:   'Yenn'
			tracks: 1
		},
		Artist{
			name: 'Nobody'
		},
	]
	for query, expected in {
		'':                   ['Sophie Sugar', 'Yenn', 'Nobody']
		'name:yenn':          ['Yenn']
		'name~o':             ['Sophie Sugar', 'Nobody']
		'mixes>0':            ['Sophie Sugar']
		'mixes:0 tracks:0':   ['Nobody']
		'tracks:1..5':        ['Sophie Sugar', 'Yenn']
		'notes~symphony':     ['Sophie Sugar']
		'notes:':             ['Yenn', 'Nobody']
		'symphony or nobody': ['Sophie Sugar', 'Nobody']
		'not (mixes>=1)':     ['Yenn', 'Nobody']
	} {
		filter := parse_filter([query], artist_filter)!
		assert artists.filter(filter.matches(it)).map(it.name) == expected, query
	}

	if _ := parse_filter(['artist:yenn'], artist_filter) {
		assert false
	} else {
		assert err.msg().contains('artist'), err.msg()
	}
}

fn test_sort_tracks() {
	mut tracks := [
		Track{
			id:     '1'
			artist: 'yenn'
			title:  'Monzen'
		},
		Track{
			id:     '2'
			artist: 'Aly & Fila'
			title:  'We Control The Sunlight'
		},
		Track{
			id:    '3'
			title: 'Intro'
		},
		Track{
			id:     '4'
			artist: 'Aly & Fila'
			title:  'future sound'
		},
		Track{
			id:     '5'
			artist: 'Yenn'
			title:  'Monzen'
		},
		Track{
			id:     '6'
			artist: 'Aly'
			title:  'Zzz'
		},
	]
	sort_tracks(mut tracks)

	assert tracks.map(it.id) == ['3', '6', '4', '2', '1', '5']
}

fn test_track_name() {
	assert track_name('7 Baltic & Ledo', 'Taurus (Frank Dueffel Remix)') == TrackName{
		artist:  '7 Baltic & Ledo'
		title:   'Taurus'
		version: 'Frank Dueffel Remix'
	}
	assert track_name('Accadia', 'Blind Visions (Neptune Project Remix) [Symphony Timeless Tune]') == TrackName{
		artist:  'Accadia'
		title:   'Blind Visions'
		version: 'Neptune Project Remix'
		notes:   'Symphony Timeless Tune'
	}
	// Only the last parentheses are the version.
	assert track_name('Alex', 'Antara (The Circle) (Dub Mix)') == TrackName{
		artist:  'Alex'
		title:   'Antara (The Circle)'
		version: 'Dub Mix'
	}
	assert track_name('A', 'B (C (D) Remix)').version == 'C (D) Remix'
	assert track_name('A', 'Never Enough') == TrackName{
		artist: 'A'
		title:  'Never Enough'
	}
	// These are not a version.
	assert track_name('A', '(Untitled)').title == '(Untitled)'
	assert track_name('A', 'Part (One) of Two').title == 'Part (One) of Two'
	assert track_name('A', 'Broken) Title').title == 'Broken) Title'
	assert track_name('A', 'Empty ()').version == ''

	// Square brackets can be anywhere, and there can be several.
	assert track_name('A [Live]', '[Tune of the Week] Title [Promo] (Remix)') == TrackName{
		artist:  'A'
		title:   'Title'
		version: 'Remix'
		notes:   'Live; Tune of the Week; Promo'
	}
	assert track_name('A', 'Not [closed').title == 'Not [closed'

	// ID is an artist that isn't known.
	for artist in ['ID', 'id', ' Id ', ''] {
		assert track_name(artist, 'ID (ID Remix)') == TrackName{
			version: 'ID Remix'
		}
		assert track_name(artist, ' id ') == TrackName{}
	}
	assert track_name('IDA', 'Idaho (Ideal Mix)') == TrackName{
		artist:  'IDA'
		title:   'Idaho'
		version: 'Ideal Mix'
	}
	// A title that isn't known can have a version that is.
	assert track_name('A', 'ID (Dub Mix)') == TrackName{
		artist:  'A'
		version: 'Dub Mix'
	}
}

fn test_unknown_version() {
	assert unknown_version('ID Remix')? == ' Remix'
	assert unknown_version('id')? == ''
	assert unknown_version('Id & Someone Mashup')? == ' & Someone Mashup'
	assert unknown_version('') == none
	assert unknown_version('Ideal Mix') == none
	assert unknown_version('Dub Mix') == none

	assert version_html('ID Remix') == '<i>ID</i> Remix'
	assert version_html('A & B Remix') == 'A &amp; B Remix'
	assert version_html('') == ''
}

fn test_visible_length() {
	assert visible_length('ID') == 2
	assert visible_length('\x1b[3mID\x1b[23m') == 2
	assert visible_length('pølaroit') == 8
}

fn test_artist_link() {
	_, linker := tracks_page.at('/tracks').start('mixes>1')!
	assert linker.name('artist', 'Yenn') == linker.link('artist', 'Yenn')
	assert linker.name('title', '') == '<a href="/tracks?q=mixes%3E1+title%3A" title="title:"><i>ID</i></a>'
	assert linker.name('artist', '') == '<a href="/tracks?q=mixes%3E1+artist%3A" title="artist:"><i>ID</i></a>'
}

fn test_grouping_filter() {
	groupings := [
		Grouping{
			mixes:    30
			tracks:   156
			earliest: '2010-05-07'
			latest:   '2026'
		},
		Grouping{
			name:     'Colorcast'
			listened: 3
			mixes:    4
			earliest: '2026'
			latest:   '2026'
			notes:    'Weekly'
		},
		Grouping{
			name: 'Gone'
		},
	]
	for query, expected in {
		'':                    ['', 'Colorcast', 'Gone']
		'name:colorcast':      ['Colorcast']
		'name:':               ['']
		'cast':                ['Colorcast']
		'mixes>4':             ['']
		'tracks:0':            ['Colorcast', 'Gone']
		'notes~week':          ['Colorcast']
		'listened>0':          ['Colorcast']
		'earliest<2011':       ['']
		'earliest:2026':       ['Colorcast']
		'latest>=2026':        ['', 'Colorcast']
		'latest:':             ['Gone']
		'earliest:2010..2012': ['']
	} {
		filter := parse_filter([query], grouping_filter)!
		assert groupings.filter(filter.matches(it)).map(it.name) == expected, query
	}
	assert count_link(mixes_page.at('/mixes'), 'grouping', 'Colorcast', 4).contains('href="/mixes?q=grouping%3AColorcast"')
	// The mixes that have no grouping.
	assert page_link(mixes_page.at('/mixes'), 'grouping', 'Colorcast', 'Colorcast') == '<a href="/mixes?q=grouping%3AColorcast" title="grouping:Colorcast">Colorcast</a>'
	assert page_link(mixes_page.at('/mixes'), 'grouping', '', '<i>No grouping</i>') == '<a href="/mixes?q=grouping%3A" title="grouping:"><i>No grouping</i></a>'
	assert page_link(mixes_page.at('/mixes'), 'grouping', 'A "B"', 'x') == 'x'
	assert count_link(mixes_page.at('/mixes'), 'grouping', '', 30) == '<a href="/mixes?q=grouping%3A" title="grouping:">30</a>'
}

fn test_genre_filter() {
	genres := [
		Genre{
			mixes: 2
		},
		Genre{
			name:  'Melodic Progressive'
			mixes: 4
		},
		Genre{
			name:     'Trance'
			listened: 2
			mixes:    15
		},
	]
	for query, expected in {
		'':                           ['', 'Melodic Progressive', 'Trance']
		'name:trance':                ['Trance']
		'name:"melodic progressive"': ['Melodic Progressive']
		'name:':                      ['']
		'prog':                       ['Melodic Progressive']
		'mixes>=4':                   ['Melodic Progressive', 'Trance']
		'listened:1..':               ['Trance']
		'mixes:2':                    ['']
	} {
		filter := parse_filter([query], genre_filter)!
		assert genres.filter(filter.matches(it)).map(it.name) == expected, query
	}
	assert count_link(mixes_page.at('/mixes'), 'genre', 'Melodic Progressive', 4).contains('href="/mixes?q=genre%3A%22Melodic+Progressive%22"')
	assert count_link(mixes_page.at('/mixes'), 'genre', '', 2).contains('href="/mixes?q=genre%3A"')
}

fn test_tracklist_filter() {
	entries := [
		TracklistEntry{
			mix:    test_mixes[0]
			number: 1
			track:  Track{
				id:      'aaaa0001'
				artist:  'Yenn'
				title:   'Monzen'
				version: 'Stoneface & Terminal Remix'
			}
			start:  12
			length: 343
		},
		TracklistEntry{
			mix:    test_mixes[0]
			number: 2
			track:  Track{
				id:     'aaaa0002'
				artist: 'Joel Gershom'
				title:  'Purple Sunset'
			}
			start:  355
			length: 230
			notes:  'Tune of the Week'
		},
		TracklistEntry{
			mix:    test_mixes[2]
			number: 12
			track:  Track{
				id: 'aaaa0003'
			}
			start:  3725
			length: 3605
		},
	]
	assert entries[1].id() == '3fa9c2d1-2'
	for query, expected in {
		'':                          '1 2 12'
		'id:3fa9c2d1-2':             '2'
		'id:3fa9c2d1':               ''
		'mix_id:3fa9c2d1':           '1 2'
		'track_id:aaaa0003':         '12'
		'track:2..':                 '2 12'
		'artist:yenn':               '1'
		'artist:':                   '12'
		'title:':                    '12'
		'version~stoneface':         '1'
		'notes~week':                '2'
		'week':                      '2'
		'mix~colorcast':             '1 2'
		'mix_artist:"sound quelle"': '1 2'
		'grouping:colorcast yenn':   '1'
		'date:2010':                 '12'
		'start>1:00':                '2 12'
		'start:1:02:05':             '12'
		'length:5:43':               '1'
		'length>5:30':               '1 12'
		'length:1:00:05':            '12'
		'length:3:00..6:00':         '1 2'
	} {
		filter := parse_filter([query], tracklist_filter)!
		assert entries.filter(filter.matches(it)).map(it.number.str()).join(' ') == expected, query
	}
	assert count_link(tracklists_page.at('/tracklists'), 'mix_id', '3fa9c2d1', 13) == '<a href="/tracklists?q=mix_id%3A3fa9c2d1" title="mix_id:3fa9c2d1">13</a>'
	assert format_short_duration(343) == '5:43'
	assert format_short_duration(3725) == '1:02:05'
}

fn test_covers() {
	assert cover_id([u8(1), 2, 3]) == '039058c6f2c0cb49'
	assert cover_id([u8(1), 2, 3]) != cover_id([u8(1), 2, 4])
	assert is_cover_id('039058c6f2c0cb49')
	assert !is_cover_id('039058c6f2c0cb4')
	assert !is_cover_id('../../../etc/pass')
	assert !is_cover_id('039058c6f2c0cb4g')

	assert cover_html('039058c6f2c0cb49') == '<img src="/covers/039058c6f2c0cb49" alt="" width="40" height="40" loading="lazy">'
	assert cover_html('') == ''
	assert cover_html('"><script>') == ''
}

fn test_love() {
	assert love_text(true) == 'yes'
	assert love_text(false) == ''
	assert shown_love(true) == '♥'
	assert shown_love(false) == ''
	assert love_html(true).contains('❤️')
	assert love_html(false) == ''

	loved := Mix{
		id:   'a'
		love: true
	}
	not_loved := Mix{
		id: 'b'
	}
	for query, expected in {
		'love:yes':     ['a']
		'love:':        ['b']
		'not love:yes': ['b']
	} {
		filter := parse_filter([query], mix_filter)!
		assert [loved, not_loved].filter(filter.matches(it)).map(it.id) == expected, query
	}
	// Every kind can be filtered by love.
	for kind in [genre_filter, grouping_filter, artist_filter, mix_filter, tracklist_filter,
		track_filter] {
		parse_filter(['love:yes'], kind)!
	}
}

fn test_tracklist_title() {
	// What the page says its title is comes first.
	assert tracklist_title('<html><head><title>Something else | 1001Tracklists</title>
<meta name="x" content="no"><meta property="og:title" content="Sound Quelle - Colorcast 291  2026-10-15">')! == 'Sound Quelle - Colorcast 291 2026-10-15'
	assert tracklist_title('<title>Above &amp; Beyond - Group Therapy 600 | 1001Tracklists</title>')! == 'Above & Beyond - Group Therapy 600'
	assert tracklist_title('<title lang="en">\n A - B \n</title>')! == 'A - B'
	// The pages of the site that are not a tracklist.
	for page in ['', '<p>nothing</p>',
		"<title>1001Tracklists &sdot; The World's Leading DJ Tracklist/Playlist Database</title>",
		'<meta property="og:title" content="1001Tracklists - Search">'] {
		if _ := tracklist_title(page) {
			assert false, page
		}
	}
}

fn test_is_tracklists_url() {
	assert is_tracklists_url('https://www.1001tracklists.com/tracklist/2htg687k/x.html')
	assert is_tracklists_url('https://1001tracklists.com/')
	assert !is_tracklists_url('https://not1001tracklists.com/')
	assert !is_tracklists_url('https://1001tracklists.com.example.org/')
	assert !is_tracklists_url('http://127.0.0.1:8080/views/abc')
	assert !is_tracklists_url('')
}

fn test_search_terms() {
	assert search_terms(Mix{ artist: 'Sound Quelle', title: 'Colorcast 291' }) == 'Sound Quelle Colorcast 291'
	assert search_terms(Mix{ title: 'Colorcast 291' }) == 'Colorcast 291'
}

fn test_bookmarklet() {
	with := Tabs{
		address: '127.0.0.1:8080'
	}.shell('x', '', '', '')
	assert with.contains('f.action=&#34;http://127.0.0.1:8080/import&#34;')
	assert with.contains('>Send to turnip</a>')
	assert !Tabs{}.shell('x', '', '', '').contains('Send to turnip')
	assert is_host('localhost:8080') && is_host('[::1]:8080') && is_host('turnip.local')
	assert !is_host('') && !is_host('a"b') && !is_host('a/b')
}

fn test_take_set_args() {
	rest, sets := take_set_args(['turnip', 'mixes', 'artist~Above title~69', '-set-love=true',
		'--db', 'x.turnip', '--set-Love=', '-x', '---set-love=1', 'set-love=1'])!
	assert rest == ['turnip', 'mixes', 'artist~Above title~69', '--db', 'x.turnip', '-x',
		'---set-love=1', 'set-love=1']
	assert sets == [SetArg{'love', 'true'}, SetArg{'love', ''}]
	for arg in ['-set-love', '--set-=true', '-set-'] {
		if _, _ := take_set_args([arg]) {
			assert false, arg
		}
	}
}

fn test_set_mixes() {
	path := os.join_path(os.temp_dir(), 'turnip_set_test_${os.getpid()}.turnip')
	os.rm(path) or {}
	defer {
		for file in os.glob('${path}*') or { [] } {
			os.rm(file) or {}
		}
	}
	init_db(path)!
	mut db := open_db(path)!
	for id in ['aaaaaaaa', 'bbbbbbbb'] {
		db.query("INSERT INTO files (path, id, title, love) VALUES ('/${id}.mp3', '${id}', 'Mix ${id}', FALSE)")!
	}
	db.close()

	all := parse_filter([], mix_filter)!
	loved := parse_filter(['love:yes'], mix_filter)!
	first := find_mixes(path, parse_filter(['id:aaaaaaaa'], mix_filter)!)!
	assert first.len == 1

	// Only what matched is changed, and nothing else of it.
	changed := set_mixes(path, first, [SetArg{'love', 'true'}])!
	assert changed.map(it.love) == [true]
	assert find_mixes(path, loved)!.map(it.id) == ['aaaaaaaa']
	assert find_mixes(path, all)!.map(it.title) == ['Mix aaaaaaaa', 'Mix bbbbbbbb']

	// The last of the same field is the one that is set.
	set_mixes(path, find_mixes(path, all)!, [SetArg{'love', 'yes'}, SetArg{'love', 'FALSE'}])!
	assert find_mixes(path, loved)!.len == 0

	// The fields of the audio file can't be set, and nothing is changed when
	// any of them is wrong.
	for set in [SetArg{'duration', 'x'}, SetArg{'nothing', 'x'}, SetArg{'love', 'maybe'},
		SetArg{'love', ''}, SetArg{'date', 'someday'}] {
		if _ := set_mixes(path, find_mixes(path, all)!, [SetArg{'love', 'true'}, set]) {
			assert false, set.field
		}
	}
	assert find_mixes(path, loved)!.len == 0
	assert set_mixes(path, [], [SetArg{'love', 'true'}])!.len == 0
}

fn test_id3_text_frame() {
	// ID3v2.3 is ISO-8859-1 when it can be, and otherwise UTF-16.
	assert id3_text_frame(3, 'TIT2', 'Café') == [u8(`T`), `I`, `T`, `2`, 0, 0, 0, 5, 0, 0, 0,
		`C`, `a`, `f`, 0xe9]
	assert id3_text_frame(3, 'TIT2', 'A–')[4..] == [u8(0), 0, 0, 7, 0, 0, 1, 0xff, 0xfe, `A`,
		0, 0x13, 0x20]
	// ID3v2.4 is UTF-8, and its size has 7 bits in each byte.
	assert id3_text_frame(4, 'TIT2', 'é')[4..] == [u8(0), 0, 0, 3, 0, 0, 3, 0xc3, 0xa9]
	assert id3_text_frame(4, 'TIT2', 'x'.repeat(200))[4..8] == [u8(0), 0, 1, 73]
	for version in [3, 4] {
		for value in ['', 'Group Therapy 698 !', 'été – ♥ 𝄞'] {
			assert id3_decode_text(id3_text_frame(version, 'TIT2', value)[10..]) == value
		}
	}
}

fn test_id3_frames() {
	artist := id3_text_frame(3, 'TPE1', 'Artist')
	old := id3_text_frame(3, 'TIT2', 'Old')
	grouping := id3_text_frame(3, 'GRP1', 'Colorcast')
	mut tag := []u8{}
	tag << artist
	tag << old
	tag << grouping
	tag << old
	tag << []u8{len: 20}
	frames := id3_parse_frames(tag, 3)!
	assert frames.map(it.id) == ['TPE1', 'TIT2', 'GRP1', 'TIT2']
	assert id3_join(frames) == tag[..tag.len - 20]
	assert id3_parse_frames([]u8{len: 30}, 3)!.len == 0

	// A frame is where the first one was, the other frames and their order are
	// kept, and there is only one of it.
	title := id3_put_text(frames, 3, 'TIT2', 'A new title')
	assert title.map(it.id) == ['TPE1', 'TIT2', 'GRP1']
	assert title[1].raw == id3_text_frame(3, 'TIT2', 'A new title')
	assert title[0].raw == artist && title[2].raw == grouping
	// It's after the other frames when there wasn't one, and it's removed
	// without a value.
	assert id3_put_text(frames, 3, 'TALB', 'Album').map(it.id) == ['TPE1', 'TIT2', 'GRP1', 'TIT2',
		'TALB']
	assert id3_put_text(frames, 3, 'TIT2', '').map(it.id) == ['TPE1', 'GRP1']
	assert id3_put_text(frames, 3, 'TALB', '').map(it.id) == ['TPE1', 'TIT2', 'GRP1', 'TIT2']

	// A tag that can't be read is not changed.
	mut broken := artist.clone()
	broken << [u8(`T`), `I`, `T`, `2`, 0, 0, 9, 9, 0, 0, 1]
	mut after := artist.clone()
	after << [u8(0), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7]
	for bad in [broken, after] {
		if _ := id3_parse_frames(bad, 3) {
			assert false
		}
	}
}

fn test_id3_set_field() {
	for version in [3, 4] {
		none_yet := []Id3Frame{}
		// The fields that are a text frame.
		for field, id in id3_text_fields {
			set := id3_set_field(none_yet, version, field, 'Value – ${field}')!
			assert set.map(it.id) == [id]
			assert id3_decode_text(set[0].raw[10..]) == 'Value – ${field}'
			assert id3_set_field(set, version, field, '')!.len == 0
		}
		// Every field can be written.
		for field in id3_fields {
			assert id3_set_field(none_yet, version, field, '2026')!.len > 0, field
		}
		if _ := id3_set_field(none_yet, version, 'love', 'true') {
			assert false
		}

		// The grouping is where the file has it, and GRP1 otherwise.
		grp1 := Id3Frame{'GRP1', id3_text_frame(version, 'GRP1', 'Old')}
		tit1 := Id3Frame{'TIT1', id3_text_frame(version, 'TIT1', 'Old')}
		assert id3_set_field(none_yet, version, 'grouping', 'New')!.map(it.id) == ['GRP1']
		assert id3_set_field([tit1], version, 'grouping', 'New')!.map(it.id) == ['TIT1']
		both := id3_set_field([tit1, grp1], version, 'grouping', 'New')!
		assert both.map(it.id) == ['TIT1', 'GRP1']
		assert id3_decode_text(both[1].raw[10..]) == 'New'
		assert id3_set_field([tit1, grp1], version, 'grouping', '')!.len == 0

		// The comment is the one without a description.
		other := Id3Frame{'COMM', id3_frame(version, 'COMM', [u8(0), `e`, `n`, `g`, `i`, `T`, `u`,
			`n`, 0, `x`])}
		plain := Id3Frame{'COMM', id3_comment_frame(version, 'Old')}
		assert !id3_is_plain_comment(other)
		assert id3_is_plain_comment(plain)
		assert id3_is_plain_comment(Id3Frame{'COMM', id3_comment_frame(version, 'Old – ♥')})
		comment := id3_set_field([other, plain], version, 'comment', 'New – ♥')!
		assert comment.len == 2
		assert comment[0].raw == other.raw
		assert comment[1].raw == id3_comment_frame(version, 'New – ♥')
		assert id3_set_field([other, plain], version, 'comment', '')!.map(it.raw) == [
			other.raw,
		]
		assert id3_set_field([other], version, 'comment', 'New')!.len == 2
	}

	// A comment is the encoding, the language, an empty description and the
	// text.
	assert id3_comment_frame(3, 'Hi')[10..] == [u8(0), `e`, `n`, `g`, 0, `H`, `i`]
	assert id3_comment_frame(4, 'é')[10..] == [u8(3), `e`, `n`, `g`, 0, 0xc3, 0xa9]
	assert id3_comment_frame(3, '–')[10..] == [u8(1), `e`, `n`, `g`, 0xff, 0xfe, 0, 0, 0xff,
		0xfe, 0x13, 0x20]

	// ID3v2.4 has the date in one frame.
	old_year := Id3Frame{'TYER', id3_text_frame(4, 'TYER', '2001')}
	v4 := id3_set_field([old_year], 4, 'date', '2010-05-07')!
	assert v4.map(it.id) == ['TDRC']
	assert id3_decode_text(v4[0].raw[10..]) == '2010-05-07'
	assert id3_decode_text(id3_set_field([]Id3Frame{}, 4, 'date', '2010-05')![0].raw[10..]) == '2010-05'
	assert id3_set_field(v4, 4, 'date', '')!.len == 0

	// ID3v2.3 has the year, and the day and the month, in two.
	old_date := Id3Frame{'TDRC', id3_text_frame(3, 'TDRC', '2001')}
	// A time of day would be read as part of the date.
	old_time := Id3Frame{'TIME', id3_text_frame(3, 'TIME', '0000')}
	v3 := id3_set_field([old_date, old_time], 3, 'date', '2010-05-07')!
	assert v3.map(it.id) == ['TYER', 'TDAT']
	assert v3.map(id3_decode_text(it.raw[10..])) == ['2010', '0705']
	year := id3_set_field(v3, 3, 'date', '2026')!
	assert year.map(it.id) == ['TYER']
	assert id3_decode_text(year[0].raw[10..]) == '2026'
	assert id3_set_field(v3, 3, 'date', '')!.len == 0
	for version, date in {
		3: '2010-05'
		4: 'May 2010'
	} {
		if _ := id3_set_field([]Id3Frame{}, version, 'date', date) {
			assert false, date
		}
	}
}

fn test_id3_write_fields() {
	audio := 'not really audio'.repeat(1000).bytes()
	for version in [u8(3), 4] {
		path := os.join_path(os.temp_dir(), 'turnip_id3_test_${os.getpid()}_${version}.mp3')
		defer {
			os.rm(path) or {}
		}
		mut frames := id3_text_frame(version, 'TPE1', 'Sound Quelle')
		frames << id3_text_frame(version, 'TIT2', 'Colorcast 291')
		frames << id3_text_frame(version, 'GRP1', 'Colorcast')
		// A tag of 100 bytes, so there is some padding.
		mut content := [u8(`I`), `D`, `3`, version, 0, 0, 0, 0, 0, 100]
		content << frames
		content << []u8{len: 100 - frames.len}
		content << audio
		os.write_file_array(path, content)!

		// It fits in the padding, so the file is the same size.
		id3_write_fields(path, [SetArg{'title', 'Colorcast 291 – ♥'}])!
		assert id3_text_frames(path) == {
			'TPE1': 'Sound Quelle'
			'TIT2': 'Colorcast 291 – ♥'
			'GRP1': 'Colorcast'
		}
		assert os.file_size(path) == u64(content.len)
		assert os.read_bytes(path)![110..] == audio

		// It doesn't fit, so the tag is larger and the audio is after it.
		long := 'A long title. '.repeat(20)
		id3_write_fields(path, [SetArg{'title', long}])!
		assert id3_text_frames(path)['TIT2'] == long.trim_space()
		assert id3_text_frames(path)['GRP1'] == 'Colorcast'
		after := os.read_bytes(path)!
		assert after.len > content.len + id3_padding
		assert after[after.len - audio.len..] == audio
		assert after[10 + id3_syncsafe(after[6..10])..] == audio
		assert os.ls(os.temp_dir())!.filter(it.contains('turnip_id3_test_${os.getpid()}_${version}.mp3.turnip-')).len == 0

		// Several fields in one write, where one is added and one is removed.
		id3_write_fields(path, [SetArg{'album', 'An album'}, SetArg{'artist', ''},
			SetArg{'grouping', 'Other'}, SetArg{'genre', 'Trance'}])!
		assert id3_text_frames(path) == {
			'TIT2': long.trim_space()
			'GRP1': 'Other'
			'TALB': 'An album'
			'TCON': 'Trance'
		}

		// Nothing is written when one of the fields can't be.
		before := os.read_bytes(path)!
		if _ := id3_write_fields(path, [SetArg{'title', 'x'}, SetArg{'date', 'someday'}]) {
			assert false
		}
		assert os.read_bytes(path)! == before
	}

	// The files that have no tag that can be written are not changed.
	for content in ['no tag at all', 'ID3\x02\x00\x00\x00\x00\x00\x00', 'ID3\x04\x00\x80\x00\x00\x00\x00'] {
		path := os.join_path(os.temp_dir(), 'turnip_id3_test_${os.getpid()}_bad.mp3')
		os.write_file(path, content)!
		if _ := id3_write_fields(path, [SetArg{'title', 'x'}]) {
			assert false, content
		}
		assert os.read_file(path)! == content
		os.rm(path)!
	}
}

fn test_mix_command() {
	assert mix_command(default_db_path, '6f7a601a', []) == ['mixes', 'id:6f7a601a']
	args := mix_command('/tmp/my mixes.turnip', '6f7a601a', [SetArg{'love', 'true'},
		SetArg{'title', 'Group Therapy 698 !'}])
	assert args == ['mixes', '--db', '/tmp/my mixes.turnip', 'id:6f7a601a', '-set-love=true',
		'-set-title=Group Therapy 698 !']
	assert shown_command(args) == "turnip mixes --db '/tmp/my mixes.turnip' id:6f7a601a -set-love=true -set-title='Group Therapy 698 !'"
	assert shown_command(mix_command(default_db_path, 'abc', [SetArg{'title', ''}])) == "turnip mixes id:abc -set-title=''"

	// The command is the arguments again, after a shell and take_set_args.
	rest, sets := take_set_args(args)!
	assert rest == ['mixes', '--db', '/tmp/my mixes.turnip', 'id:6f7a601a']
	assert sets == [SetArg{'love', 'true'}, SetArg{'title', 'Group Therapy 698 !'}]
}

fn test_shell_quote() {
	assert shell_quote('id:6f7a601a') == 'id:6f7a601a'
	assert shell_quote('a/b-c_d.e,f@g%h+i=j') == 'a/b-c_d.e,f@g%h+i=j'
	assert shell_quote('') == "''"
	assert shell_quote('two words') == "'two words'"
	assert shell_quote('$(rm) `x` "y" !') == '\'$(rm) `x` "y" !\''
	assert shell_quote("it's") == "'it'\\''s'"
	assert shell_quote('été') == "'été'"
}

fn test_edit_fields() {
	// Every field that can be set can be edited, and the other way around.
	assert mix_edit_fields.map(it.name) == mix_set_fields
	assert mix_edit_fields.filter(it.boolean).map(it.name) == ['love']
	// The fields of the audio file are the ones that are not only in the
	// database, and they are all fields of a mix.
	assert mix_set_fields.filter(it !in id3_fields) == ['love']
	assert mix_set_fields.all(it in mix_filter.fields)
	mix := Mix{
		title:   'Colorcast 291'
		comment: 'A comment'
		love:    true
	}
	assert edit_value(mix, 'love') == 'true'
	assert edit_value(mix, 'title') == 'Colorcast 291'
	assert edit_value(mix, 'comment') == 'A comment'
	assert edit_value(mix, 'album') == ''
	// The script of the edit page quotes the same as shell_quote.
	assert edit_js.contains('/^[A-Za-z0-9_@%+=:,.\\/-]+$/')
}

fn test_mix_details() {
	assert format_seconds(0) == '0:00:00'
	assert format_seconds(3599.6) == '1:00:00'
	assert format_seconds(7384.2) == '2:03:04'

	path := os.join_path(os.temp_dir(), 'turnip_details_test_${os.getpid()}.turnip')
	os.rm(path) or {}
	defer {
		for file in os.glob('${path}*') or { [] } {
			os.rm(file) or {}
		}
	}
	init_db(path)!
	mut db := open_db(path)!
	db.query("INSERT INTO files (path, id, title, love, size, duration, format, bit_rate, sample_rate, channels) VALUES ('/mixes/a.mp3', 'aaaaaaaa', 'Mix', FALSE, 133175704, 3361.5, 'mp3', 320000, 44100, 2)")!
	db.query("INSERT INTO files (path, id, love, duration) VALUES ('/mixes/b.mp3', 'bbbbbbbb', FALSE, 60)")!
	db.close()

	details := mix_details(path, find_mix(path, 'aaaaaaaa')!)!
	assert details.map(it.label) == ['ID', 'Path', 'Size', 'Duration', 'Format', 'Bit rate',
		'Sample rate', 'Channels']
	assert details.map(it.value) == ['aaaaaaaa', '/mixes/a.mp3', '127.0 MB (133175704 bytes)',
		'0:56:02', 'mp3', '320 kb/s', '44100 Hz', '2']
	// What the file doesn't have is left out.
	assert mix_details(path, find_mix(path, 'bbbbbbbb')!)!.map(it.label) == ['ID', 'Path', 'Duration']
}

fn test_split_number_total() {
	for tag, expected in {
		'5':       ['5', '']
		'5/12':    ['5', '12']
		' 5 / 12': ['5', '12']
		'/12':     ['', '12']
		'':        ['', '']
	} {
		number, total := split_number_total(tag)
		assert [number, total] == expected, tag
	}
}

fn test_id3_number_and_total() {
	text := fn (frames []Id3Frame) []string {
		return frames.map('${it.id}=${id3_decode_text(it.raw[10..])}')
	}
	for version in [3, 4] {
		mut frames := []Id3Frame{}
		// The number and the total are one frame, and setting one keeps the
		// other.
		frames = id3_set_field(frames, version, 'track', '5')!
		assert text(frames) == ['TRCK=5']
		frames = id3_set_field(frames, version, 'track_total', '12')!
		assert text(frames) == ['TRCK=5/12']
		frames = id3_set_field(frames, version, 'track', '6')!
		assert text(frames) == ['TRCK=6/12']
		frames = id3_set_field(frames, version, 'disc', '1/2')!
		assert text(frames) == ['TRCK=6/12', 'TPOS=1/2']
		frames = id3_set_field(frames, version, 'disc_total', '3')!
		assert text(frames) == ['TRCK=6/12', 'TPOS=1/3']
		frames = id3_set_field(frames, version, 'track_total', '')!
		assert text(frames) == ['TRCK=6', 'TPOS=1/3']
		// Without either of them there is no frame.
		frames = id3_set_field(id3_set_field(frames, version, 'disc', '')!, version, 'disc_total',
			'')!
		assert text(frames) == ['TRCK=6']
		if _ := id3_set_field(frames, version, 'track_total', '1/2') {
			assert false
		}
	}
}

fn test_id3_total_needs_a_number() {
	path := os.join_path(os.temp_dir(), 'turnip_id3_test_${os.getpid()}_total.mp3')
	defer {
		os.rm(path) or {}
	}
	mut content := [u8(`I`), `D`, `3`, 3, 0, 0, 0, 0, 0, 100]
	content << []u8{len: 100}
	content << 'audio'.bytes()
	os.write_file_array(path, content)!

	// A total on its own is refused, and the file is not changed.
	if _ := id3_write_fields(path, [SetArg{'track_total', '12'}]) {
		assert false
	}
	assert os.read_bytes(path)! == content
	id3_write_fields(path, [SetArg{'track', '5'}, SetArg{'track_total', '12'}, SetArg{'disc', '1/2'}])!
	assert id3_text_frames(path) == {
		'TRCK': '5/12'
		'TPOS': '1/2'
	}
	if _ := id3_write_fields(path, [SetArg{'disc', ''}]) {
		assert false
	}
	// They can be removed together, in either order.
	id3_write_fields(path, [SetArg{'disc', ''}, SetArg{'disc_total', ''}])!
	id3_write_fields(path, [SetArg{'track_total', ''}, SetArg{'track', ''}])!
	assert id3_text_frames(path).len == 0
}

fn test_set_args_with_a_dash() {
	_, sets := take_set_args(['-set-track-total=12', '--set-disc_total=2'])!
	assert sets == [SetArg{'track_total', '12'}, SetArg{'disc_total', '2'}]
	assert mix_edit_fields.filter(it.name == 'track_total')[0].label == 'Track total'
	for field in ['track_total', 'disc', 'disc_total'] {
		assert field in mix_set_fields && field in id3_fields && field in mix_filter.fields
	}
	mix := Mix{
		track:       '5'
		track_total: '12'
		disc:        '1'
		disc_total:  '2'
	}
	assert parse_filter(['track_total:12 disc:1 disc_total>1'], mix_filter)!.matches(mix)
	assert !parse_filter(['disc:2'], mix_filter)!.matches(mix)
	assert edit_value(mix, 'disc_total') == '2'
}

fn test_jpeg_dimensions() {
	// The start of the image, a segment to skip, and then the start of frame
	// with a height of 180 and a width of 256.
	mut jpeg := [u8(0xff), 0xd8, 0xff, 0xe0, 0, 4, 1, 2, 0xff, 0xdb, 0, 3, 9]
	for marker in [u8(0xc0), 0xc2] {
		mut image := jpeg.clone()
		image << [u8(0xff), 0xff, marker, 0, 11, 8, 0, 180, 1, 0, 3]
		width, height := jpeg_dimensions(image) or { panic('no dimensions') }
		assert width == 256 && height == 180
	}
	// A table is not a frame, and what isn't a JPEG has none.
	jpeg << [u8(0xff), 0xc4, 0, 9, 8, 0, 180, 1, 0, 3, 0]
	for data in [jpeg, 'not an image'.bytes(), []u8{}, [u8(0xff), 0xd8, 0xff, 0xc0, 0, 11]] {
		if _, _ := jpeg_dimensions(data) {
			assert false
		}
	}
}

fn test_add_cover() {
	path := os.join_path(os.temp_dir(), 'turnip_cover_test_${os.getpid()}.turnip')
	os.rm(path) or {}
	defer {
		for file in os.glob('${path}*') or { [] } {
			os.rm(file) or {}
		}
	}
	init_db(path)!
	mut db := open_db(path)!
	defer {
		db.close()
	}
	data := [u8(0xff), 0xd8, 0xff, 0xc0, 0, 11, 8, 0, 200, 0, 100, 3]
	mut ids := map[string]bool{}
	cover := Cover{
		id:   cover_id(data)
		data: data
	}
	add_cover(mut db, mut ids, cover)!
	add_cover(mut db, mut ids, cover)!
	mut rows := 0
	for row in db.query('SELECT content_type, format, size, width, height FROM covers')! {
		rows++
		assert row.get_string('CONTENT_TYPE')! == 'image/jpeg'
		assert row.get_string('FORMAT')! == 'jpeg'
		assert row.get_int('SIZE')! == 12
		assert row.get_int('WIDTH')! == 100
		assert row.get_int('HEIGHT')! == 200
	}
	assert rows == 1
}
