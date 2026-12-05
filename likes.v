module main

import elliotchance.vsql.vsql

// LikedTrack is a track of the tracklist of a mix that is liked on the kept
// page of its tracklist (see liked_tracks), and if it's loved already.
struct LikedTrack {
	id     string
	artist string
	title  string
	loved  bool
}

// LikesStats is what love_liked_tracks did.
struct LikesStats {
mut:
	// mixes is how many mixes have a kept page, and liked how many of them
	// have a track that is liked on it.
	mixes int
	liked int
	// tracks is the tracks that are liked, and loved the ones of them that
	// were loved by it (the others were already).
	tracks int
	loved  int
	// missing is the tracks that are liked that the tracklists of the mixes
	// don't have (such as one that is an ID there), which aren't loved.
	missing int
}

// liked_tracks are the tracks of the tracklist of a mix (by its path) that are
// liked on the page of its tracklist (see TracklistItem.liked). The tracks of
// the page are lined up with the tracks of the mix (see line_up_tracks), and
// only a track whose artist and title are alike is one, as the tracklist of
// the mix can be different to the page. A track that isn't known (ID) isn't.
fn liked_tracks(mut db Db, path string, page TracklistPage) !([]LikedTrack, []string) {
	if !page.tracks.any(it.liked) {
		return []LikedTrack{}, []string{}
	}
	mut on_page := []TrackLine{}
	for track in page.tracks {
		name := track_name(track.artist.trim_space(), track.title.trim_space())
		on_page << TrackLine{
			start:   parse_hms(track.time.trim_space()) or { -1 }
			artist:  name.artist
			title:   name.title
			version: name.version
		}
	}
	mut now := []TrackLine{}
	mut rows := []LikedTrack{}
	mut find := db.prepare('SELECT x.track_id, x.start_time, t.artist, t.title, t.version, t.loved FROM tracklists_data x JOIN tracks_data t ON t.id = x.track_id WHERE x.mix_path = ? ORDER BY x.track_number')!
	for row in find.query({
		'?1': vsql.new_varchar_value(path)
	})! {
		now << TrackLine{
			start:   row.get_f64('START_TIME')!
			artist:  text_of(row.get('ARTIST')!)
			title:   text_of(row.get('TITLE')!)
			version: text_of(row.get('VERSION')!)
		}
		rows << LikedTrack{
			id:     row.get_string('TRACK_ID')!
			artist: text_of(row.get('ARTIST')!)
			title:  text_of(row.get('TITLE')!)
			loved:  is_loved(row.get('LOVED')!)
		}
	}
	mut liked := []LikedTrack{}
	mut found := map[int]bool{}
	for i, j in line_up_tracks(on_page, now, false) {
		if !page.tracks[i].liked || rows[j].artist == '' || rows[j].title == ''
			|| track_likeness(track_words(on_page[i]), track_words(now[j])) < min_track_likeness {
			continue
		}
		found[i] = true
		if !liked.any(it.id == rows[j].id) {
			liked << rows[j]
		}
	}
	// The ones that the tracklist of the mix doesn't have.
	mut missing := []string{}
	for i, track in page.tracks {
		if track.liked && i !in found {
			missing << '${track.artist} - ${track.title}'
		}
	}

	return liked, missing
}

// love_liked_tracks loves the tracks of mixes that are liked on the kept pages
// of their tracklists (see liked_tracks): of the mixes with the IDs, or else
// of every mix that has a kept page. A track that isn't liked is left as it
// is, as a page only has what was liked when it was saved. A dry run only
// shows what would be loved.
fn love_liked_tracks(db_path string, ids []string, dry_run bool) !LikesStats {
	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	mut mixes := [][]string{}
	mut find := db.prepare('SELECT id, path, title FROM mixes_data WHERE page_gzip IS NOT NULL ORDER BY path')!
	for row in find.query(map[string]vsql.Value{})! {
		id := row.get_string('ID')!
		if ids.len == 0 || id in ids {
			mixes << [id, row.get_string('PATH')!, text_of(row.get('TITLE')!)]
		}
	}
	for id in ids {
		if !mixes.any(it[0] == id) {
			return error('the mix ${id} has no page of its tracklist, which is kept by: turnip import ${id} PAGE')
		}
	}

	mut stats := LikesStats{
		mixes: mixes.len
	}
	mut love := db.prepare('UPDATE tracks_data SET loved = TRUE, ${modified} WHERE id = ?')!
	mut page_of := db.prepare('SELECT BINARY_TO_TEXT(DECOMPRESS(page_gzip)) AS page_cache FROM mixes_data WHERE id = ? AND page_gzip IS NOT NULL')!
	mut loved_ids := map[string]bool{}
	for mix in mixes {
		mut page := ''
		for row in page_of.query({
			'?1': vsql.new_varchar_value(mix[0])
		})! {
			page = row.get_string('PAGE_CACHE')!
		}
		liked, missing := liked_tracks(mut db, mix[1], parse_tracklist_page(page))!
		if liked.len == 0 && missing.len == 0 {
			continue
		}
		stats.liked++
		stats.missing += missing.len
		mut lines := []string{}
		for track in liked {
			stats.tracks++
			if track.loved || track.id in loved_ids {
				continue
			}
			loved_ids[track.id] = true
			stats.loved++
			lines << '  ${track.artist} - ${track.title}'
			if !dry_run {
				love.query({
					'?1': vsql.new_varchar_value(track.id)
				})!
			}
		}
		for track in missing {
			lines << '  ? ${track} is not a known track of the tracklist of the mix'
		}
		if lines.len > 0 {
			println('${mix[0]} ${mix[2]}')
			for line in lines {
				println(line)
			}
		}
	}
	println('${stats.loved} tracks ${if dry_run { 'would be' } else { 'were' }} loved, of ${stats.tracks} liked in ${stats.liked} of ${stats.mixes} kept tracklist pages (the others were loved already)')
	if stats.missing > 0 {
		println('${stats.missing} liked tracks (with ?) are not known tracks of the tracklists of their mixes (or are IDs there), so they were not loved')
	}
	if dry_run {
		println('This was a dry run, so nothing was changed.')
	}

	return stats
}
