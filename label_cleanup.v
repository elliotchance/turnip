module main

import arrays
import elliotchance.vsql.vsql

// When the settings of labels change (see ignore_labels_setting), what the
// database has already is changed to what they say, as a sync only reads them
// of a cue sheet that has changed, and never takes a label away from a track
// (see apply_label_rules).

// LabelCleanup is what the rules of labels change of what the database has.
struct LabelCleanup {
mut:
	// tracks are the tracks of tracklists whose labels are comments, with the
	// labels and the comments that they have after.
	tracks []TracklistLabels
	// restored are the tracks of tracklists that have parts of their comments
	// as labels again (see LabelRules.uncommented), with the labels and the
	// comments that they have after. added are those labels of their tracks
	// (each as the ID of the track and the label).
	restored []TracklistLabels
	added    [][]string
	// track_labels are the labels of tracks that aren't labels (each as the ID
	// of the track and the label).
	track_labels [][]string
	// paths are the mixes whose cue sheets are written, as they have any of
	// them.
	paths []string
	// removed are the labels that are removed, as no track has them after,
	// with how many tracks had each. kept are those that are kept, as they
	// have notes, addresses or love that would be lost.
	removed map[string]int
	kept    []string
}

// TracklistLabels is the labels and the comment of a track of a tracklist (by
// the path of its mix and its number).
struct TracklistLabels {
	mix_path     string
	track_number int
	label        string
	notes        string
}

// CommentCache is if each label (in lower case) is a comment, as a regular
// expression is slow to match against every track.
struct CommentCache {
	rules LabelRules
mut:
	comments map[string]bool
}

fn (mut cache CommentCache) is_comment(label string) bool {
	key := label.trim_space().to_lower()
	if known := cache.comments[key] {
		return known
	}
	comment := cache.rules.is_comment(label)
	cache.comments[key] = comment

	return comment
}

fn (mut cache CommentCache) is_label(label string) bool {
	return label.trim_space().to_lower() !in cache.rules.ignored && !cache.is_comment(label)
}

// split is LabelRules.split with the cache.
fn (mut cache CommentCache) split(label string, comment string) (string, string, bool) {
	mut labels := []string{}
	mut comments := if comment.trim_space() == '' { []string{} } else { [comment.trim_space()] }
	mut moved := false
	for one in split_labels(label) {
		if cache.is_comment(one) {
			comments << one
			moved = true
		} else {
			labels << one
		}
	}
	if !moved {
		return label, comment, false
	}

	return labels.join(label_separator), comments.join(', '), true
}

// find_label_cleanup is what the rules change of what the database has:
//
//   - A label of a track of a tracklist that is a comment is its comment
//     instead, after the comment it has (with ", " between them).
//   - A track doesn't have a label that is a comment or ignored.
//   - A label that no track has after is removed, unless it has notes,
//     addresses or love.
//
//   - A part of the comment of a track of a tracklist (between ", ") that a
//     rule that was taken out made a comment is a label again, after the
//     labels it has.
//
// The cue sheets of the mixes of those tracks are written with them.
fn find_label_cleanup(mut db Db, rules LabelRules) !LabelCleanup {
	mut cache := CommentCache{
		rules: rules
	}
	mut cleanup := LabelCleanup{}
	mut paths := map[string]bool{}
	for row in db.query("SELECT mix_path, track_number, label, notes FROM tracklists_data WHERE label <> ''")! {
		label, notes, moved := cache.split(text_of(row.get('LABEL')!), text_of(row.get('NOTES')!))
		if moved {
			path := row.get_string('MIX_PATH')!
			cleanup.tracks << TracklistLabels{
				mix_path:     path
				track_number: row.get_int('TRACK_NUMBER')!
				label:        label
				notes:        notes
			}
			paths[path] = true
		}
	}
	if rules.uncommented.len > 0 {
		for row in db.query("SELECT mix_path, track_number, track_id, label, notes FROM tracklists_data WHERE notes <> ''")! {
			mut labels := split_labels(text_of(row.get('LABEL')!))
			mut comments := []string{}
			mut added := []string{}
			for part in text_of(row.get('NOTES')!).split(', ') {
				if rules.was_comment(part) && cache.is_label(part) {
					labels << part.trim_space()
					added << part.trim_space()
				} else {
					comments << part
				}
			}
			if added.len == 0 {
				continue
			}
			path := row.get_string('MIX_PATH')!
			cleanup.restored << TracklistLabels{
				mix_path:     path
				track_number: row.get_int('TRACK_NUMBER')!
				label:        labels.join(label_separator)
				notes:        comments.join(', ')
			}
			for label in added {
				cleanup.added << [row.get_string('TRACK_ID')!, label]
			}
			paths[path] = true
		}
	}
	mut tracks := map[string]bool{}
	for row in db.query('SELECT track_id, label FROM track_labels')! {
		label := row.get_string('LABEL')!
		if !cache.is_label(label) {
			id := row.get_string('TRACK_ID')!
			cleanup.track_labels << [id, label]
			tracks[id] = true
		}
	}
	if tracks.len > 0 {
		for row in db.query('SELECT DISTINCT track_id, mix_path FROM tracklists_data')! {
			if row.get_string('TRACK_ID')! in tracks {
				paths[row.get_string('MIX_PATH')!] = true
			}
		}
	}
	cleanup.paths = paths.keys()
	cleanup.paths.sort()

	mut counts := map[string]int{}
	for pair in cleanup.track_labels {
		counts[pair[1].to_lower()]++
	}
	mut with_urls := map[string]bool{}
	for row in db.query('SELECT DISTINCT label FROM label_urls')! {
		with_urls[row.get_string('LABEL')!.to_lower()] = true
	}
	for row in db.query('SELECT name, notes, loved FROM labels_data ORDER BY name')! {
		name := row.get_string('NAME')!
		if cache.is_label(name) {
			continue
		}
		if row.get_string('NOTES')!.trim_space() != '' || is_loved(row.get('LOVED')!)
			|| name.to_lower() in with_urls {
			cleanup.kept << name
		} else {
			cleanup.removed[name] = counts[name.to_lower()]
		}
	}

	return cleanup
}

// apply_label_rules changes what the database has to what the rules of labels
// say (see find_label_cleanup), and writes the cue sheets of the mixes that
// have them. A cue sheet that can't be written (such as one of several files)
// is listed, and the rest are written. With dry_run nothing is changed. It
// returns what it changed.
fn apply_label_rules(db_path string, rules LabelRules, dry_run bool) !(LabelCleanup, CueWrites) {
	mut cleanup := LabelCleanup{}
	{
		mut db := open_db(db_path)!
		defer {
			db.close()
		}
		cleanup = find_label_cleanup(mut db, rules)!
		if dry_run {
			return cleanup, CueWrites{}
		}
		mut update := db.prepare('UPDATE tracklists_data SET label = ?, notes = ? WHERE mix_path = ? AND track_number = ?')!
		for track in arrays.concat(cleanup.tracks, ...cleanup.restored) {
			update.query({
				'?1': vsql.new_varchar_value(track.label)
				'?2': vsql.new_varchar_value(track.notes)
				'?3': vsql.new_varchar_value(track.mix_path)
				'?4': vsql.new_integer_value(track.track_number)
			})!
		}
		mut delete := db.prepare('DELETE FROM track_labels WHERE track_id = ? AND label = ?')!
		for pair in cleanup.track_labels {
			delete.query({
				'?1': vsql.new_varchar_value(pair[0])
				'?2': vsql.new_varchar_value(pair[1])
			})!
		}
		mut known := map[string]bool{}
		for row in db.query('SELECT track_id, label FROM track_labels')! {
			known['${row.get_string('TRACK_ID')!} ${row.get_string('LABEL')!.to_lower()}'] = true
		}
		mut labels := map[string]bool{}
		for row in db.query('SELECT name FROM labels_data')! {
			labels[row.get_string('NAME')!.to_lower()] = true
		}
		for pair in cleanup.added {
			add_track_label(mut db, mut known, mut labels, pair[0], pair[1])!
		}
		mut remove := db.prepare('DELETE FROM labels_data WHERE name = ?')!
		for name, _ in cleanup.removed {
			remove.query({
				'?1': vsql.new_varchar_value(name)
			})!
		}
	}
	// The database already has them as the rules say, so a cue sheet that
	// isn't written is only behind it until it is.
	writes := write_cues_with(db_path, cleanup.paths, CueChange{}, true)!
	{
		mut db := open_db(db_path)!
		defer {
			db.close()
		}
		finish_sync(mut db, cleanup.paths)!
	}

	return cleanup, writes
}

// label_cleanup_lines are what apply_label_rules did (or would do, with
// dry_run), to be printed.
fn label_cleanup_lines(cleanup LabelCleanup, writes CueWrites, dry_run bool) []string {
	mut lines := []string{}
	if cleanup.tracks.len == 0 && cleanup.track_labels.len == 0 && cleanup.removed.len == 0
		&& cleanup.restored.len == 0 {
		return lines
	}
	mut names := cleanup.removed.keys()
	names.sort_with_compare(fn [cleanup] (a &string, b &string) int {
		if cleanup.removed[*a] != cleanup.removed[*b] {
			return cleanup.removed[*b] - cleanup.removed[*a]
		}
		return compare_strings(a, b)
	})
	for name in names {
		lines << '${if dry_run { 'would remove' } else { 'removed' }} label ${name} (${cleanup.removed[name]} tracks)'
	}
	for name in cleanup.kept {
		lines << 'kept label ${name}, as it has notes, addresses or love (remove it with: turnip labels -remove)'
	}
	for failed in writes.failed {
		lines << 'could not write the cue sheet of ${failed}'
	}
	verb := if dry_run { 'would be' } else { 'were' }
	cues := if dry_run {
		'${cleanup.paths.len} cue sheets would be written'
	} else {
		'${writes.written} cue sheets written${if writes.failed.len > 0 {
			', ${writes.failed.len} not'
		} else {
			''
		}}'
	}
	if cleanup.restored.len > 0 {
		lines << '${cleanup.restored.len} tracks of tracklists ${verb} given labels from their comments again'
	}
	lines << '${cleanup.tracks.len} labels of tracks of tracklists ${verb} moved to their comments, ${cleanup.track_labels.len} labels ${verb} taken away from tracks, ${cleanup.removed.len} labels ${verb} removed, ${cues}'

	return lines
}

// ParentCleanup is what is written with the parent of a label (or with what
// can't be read, see split_label_parent), which clean_label_parents changes.
struct ParentCleanup {
mut:
	// tracks are the tracks of tracklists that have any of them, with the
	// labels that they have after.
	tracks []TracklistLabels
	// labels are how many times each of them is in a tracklist, as it's
	// written. merged are the rows of the labels that are written that way.
	labels map[string]int
	merged []string
	// paths are the mixes whose cue sheets are written, with how many of their
	// tracks have any of them.
	paths map[string]int
}

fn find_label_parents(mut db Db) !ParentCleanup {
	mut cleanup := ParentCleanup{}
	for row in db.query("SELECT mix_path, track_number, label, notes FROM tracklists_data WHERE label <> ''")! {
		text := text_of(row.get('LABEL')!)
		written := split_labels(text).filter(label_without_parent(it) != it)
		if written.len == 0 {
			continue
		}
		for label in written {
			cleanup.labels[label]++
		}
		path := row.get_string('MIX_PATH')!
		cleanup.paths[path]++
		cleanup.tracks << TracklistLabels{
			mix_path:     path
			track_number: row.get_int('TRACK_NUMBER')!
			label:        clean_labels(text)
			notes:        text_of(row.get('NOTES')!)
		}
	}
	for row in db.query('SELECT name FROM labels_data ORDER BY name')! {
		name := row.get_string('NAME')!
		if label_without_parent(name) != name {
			cleanup.merged << name
		}
	}

	return cleanup
}

// clean_label_parents takes the parents away from the labels that the
// tracklists have (see clean_labels), and writes the cue sheets of the mixes
// that have them. A label that is written that way is joined with the one
// without it (see split_label_parents). A cue sheet that can't be written is
// listed, and the rest are written. With dry_run nothing is changed.
fn clean_label_parents(db_path string, dry_run bool) !(ParentCleanup, CueWrites) {
	mut cleanup := ParentCleanup{}
	{
		mut db := open_db(db_path)!
		defer {
			db.close()
		}
		cleanup = find_label_parents(mut db)!
		if dry_run || (cleanup.tracks.len == 0 && cleanup.merged.len == 0) {
			return cleanup, CueWrites{}
		}
		db.query('START TRANSACTION')!
		change_label_parents(mut db, cleanup) or {
			db.query('ROLLBACK')!
			return err
		}
		db.query('COMMIT')!
	}
	paths := cleanup.paths.keys().sorted()
	writes := write_cues_with(db_path, paths, CueChange{}, true)!
	{
		mut db := open_db(db_path)!
		defer {
			db.close()
		}
		finish_sync(mut db, paths)!
	}

	return cleanup, writes
}

fn change_label_parents(mut db Db, cleanup ParentCleanup) ! {
	mut update := db.prepare('UPDATE tracklists_data SET label = ? WHERE mix_path = ? AND track_number = ?')!
	for track in cleanup.tracks {
		update.query({
			'?1': vsql.new_varchar_value(track.label)
			'?2': vsql.new_varchar_value(track.mix_path)
			'?3': vsql.new_integer_value(track.track_number)
		})!
	}
	split_label_parents(mut db)!
}

// parent_cleanup_lines are what clean_label_parents did (or would do, with
// dry_run), to be printed.
fn parent_cleanup_lines(cleanup ParentCleanup, writes CueWrites, dry_run bool) []string {
	if cleanup.tracks.len == 0 && cleanup.merged.len == 0 {
		return ['No label is written with its parent.']
	}
	mut lines := []string{}
	for label in cleanup.labels.keys().sorted() {
		n := cleanup.labels[label]
		lines << '${label} -> ${label_without_parent(label)} (${n} ${if n == 1 {
			'track'
		} else {
			'tracks'
		}})'
	}
	for name in cleanup.merged {
		lines << 'label ${name} ${if dry_run { 'would be' } else { 'was' }} joined with ${label_without_parent(name)}'
	}
	for path in cleanup.paths.keys().sorted() {
		lines << '${path}: ${cleanup.paths[path]}'
	}
	for failed in writes.failed {
		lines << 'could not write the cue sheet of ${failed}'
	}
	verb := if dry_run { 'would be' } else { 'were' }
	cues := if dry_run {
		'${cleanup.paths.len} cue sheets would be written'
	} else {
		'${writes.written} cue sheets written${if writes.failed.len > 0 {
			', ${writes.failed.len} not'
		} else {
			''
		}}'
	}
	lines << '${cleanup.tracks.len} tracks of tracklists ${verb} changed, ${cleanup.merged.len} labels ${verb} joined with another, ${cues}'

	return lines
}
