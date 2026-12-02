#!/usr/bin/env python3
"""Read complete inventory or statement records using only the Python standard library."""
import argparse
import json
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('collection', choices=('entries', 'statements'))
    parser.add_argument('--dimension', help='Entry: tf/scope/known/severity; statement: true_finding/scope/known')
    parser.add_argument('--id', dest='record_id', help='Exact record identifier')
    parser.add_argument('--search', help='Case-insensitive substring of a statement quotation or inventory record')
    parser.add_argument('--file', help='Substring of the workspace-relative document path')
    args = parser.parse_args()
    valid = ('tf', 'scope', 'known', 'severity') if args.collection == 'entries' else ('true_finding', 'scope', 'known')
    if args.dimension and args.dimension not in valid:
        parser.error('--dimension must be one of: ' + ', '.join(valid))
    root = Path(__file__).resolve().parent
    data = json.loads((root / (args.collection + '.json')).read_text())
    results = []
    if args.collection == 'entries':
        records = ((record['path'], record, json.dumps(record, ensure_ascii=False)) for record in data)
    else:
        records = ((file['path'], record, record['quote']) for file in data['files'] for record in file['statements'])
    for path, record, searchable in records:
        if args.dimension and args.dimension not in record['dimensions']:
            continue
        if args.record_id and args.record_id != record['id']:
            continue
        if args.search and args.search.casefold() not in searchable.casefold():
            continue
        if args.file and args.file not in path:
            continue
        results.append(record if args.collection == 'entries' else {'file': path, 'statement': record})
    print(json.dumps(results, ensure_ascii=False, indent=2))


if __name__ == '__main__':
    main()
