module main

import elliotchance.vsql.vsql

// What a query lists can be removed from the database with -remove (see
// remove_kind). Nothing is removed if any of it can't be.

// remove_counts are the fields of a kind (without its prefix, see Kind.short)
// that say what has one of them, which can't be removed while any of them is
// more than 0, as a sync would add it again.
const remove_counts = ['mix_count', 'track_count']

// remove_kind removes the ones of a kind that have the keys (see Kind.key), and
// returns how many were removed:
//
//   - A mix is removed with its tracklist, its listens and its addresses (see
//     remove_mixes). Its file is not touched.
//   - A track, an artist, a label, a grouping and a genre are removed with
//     their addresses (and a track with its labels), but only when no mix
//     or track has them. With force, a label is taken away from the tracks
//     that have it first, which is written to their cue sheets (see
//     relabel_tracks).
fn remove_kind(db_path string, kind Kind, keys []string, force bool) !int {
	return match kind.name {
		'mixes' { remove_mix_keys(db_path, keys)! }
		'labels' { remove_labels(db_path, keys, force)! }
		else { remove_unused(db_path, kind, keys)! }
	}
}

// remove_labels removes the labels that have the names. With force, the
// tracks that have them don't have them after it, in their cue sheets too, and
// otherwise one that tracks have isn't removed. If a cue sheet can't be
// written it stops there, and nothing is removed.
fn remove_labels(db_path string, names []string, force bool) !int {
	if force {
		for name in names {
			relabel_tracks(db_path, name, '')!
		}
	}

	return remove_unused(db_path, labels_kind, names)!
}

// remove_mix_keys removes the mixes that have the IDs.
fn remove_mix_keys(db_path string, ids []string) !int {
	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	mut paths := []string{}
	mut find := db.prepare('SELECT path FROM mixes_data WHERE id = ?')!
	for id in ids {
		for row in find.query({
			'?1': vsql.new_varchar_value(id)
		})! {
			paths << row.get_string('PATH')!
		}
	}
	remove_mixes(mut db, paths)!

	return paths.len
}

// remove_unused removes the ones of a kind that have the keys, which no mix or
// track has, with their addresses. It's an error if any of them has any.
fn remove_unused(db_path string, kind Kind, keys []string) !int {
	counts := remove_counts.filter(fn [kind] (count string) bool {
		return kind.fields.any(it.name == kind.column(count))
	})
	result := run_query(db_path, 'SELECT ${kind.key}, ${counts.map(kind.column(it)).join(', ')} FROM ${kind.name}')!
	mut found := map[string]bool{}
	for row in result.rows {
		key := row[0].text
		if key !in keys {
			continue
		}
		found[key] = true
		mut has := []string{}
		for i, count in counts {
			n := row[i + 1].text.int()
			if n > 0 {
				one := count.all_before('_')
				has << '${n} ${if n == 1 {
					one
				} else {
					kind_of(one + 'es') or { kind_of(one + 's') or { tracks_kind } }.name
				}}'
			}
		}
		if has.len > 0 {
			shown := '"${key}"'
			force := if kind.name == 'labels' {
				'. With -force it is taken away from them first, in their cue sheets too'
			} else {
				''
			}
			return error('${kind.one} ${shown} can not be removed, as it has ${has.join(' and ')} (a sync would add it again), so nothing was removed${force}')
		}
	}

	if found.len == 0 {
		return 0
	}
	mut db := open_db(db_path)!
	defer {
		db.close()
	}
	urls := '${kind.one}_urls'
	mut delete := db.prepare('DELETE FROM ${data_table(kind.name)} WHERE ${kind.short(kind.key)} = ?')!
	// The addresses of a name are without its case.
	url_key_of := url_key(urls)
	mut delete_urls := db.prepare('DELETE FROM ${urls} WHERE ${url_key_of or {
		url_tables[urls]
	}} = ?')!
	// A track is removed with its labels.
	mut delete_labels := db.prepare('DELETE FROM track_labels WHERE track_id = ?')!
	db.query('START TRANSACTION')!
	for key, _ in found {
		delete.query({
			'?1': vsql.new_varchar_value(key)
		})!
		if kind.name == 'tracks' {
			delete_labels.query({
				'?1': vsql.new_varchar_value(key)
			})!
		}
		delete_urls.query({
			'?1': vsql.new_varchar_value(if _ := url_key_of {
				key.trim_space().to_lower()
			} else {
				key
			})
		})!
	}
	db.query('COMMIT')!

	return found.len
}
