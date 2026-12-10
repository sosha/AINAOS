# expdb decoder fixtures

`make_fixtures.py` generates deterministic synthetic dumps for
`tools/expdb_decode.py`. They are built on the fly by
`tests/unit/test_expdb.sh` (into a temporary directory) instead of being
committed as `.bin` files, so the repository stays free of binary blobs and
the expected bytes remain reviewable in source.

| Fixture | Contents | Expected decoder result |
|---|---|---|
| `clean.bin` | seq 1..3, valid | 3 valid, 0 corrupt, no tail, `--strict` 0 |
| `corrupt.bin` | seq 1 valid; seq 2 bad version; seq 3 `msg_len` 449; seq 4 bad CRC; seq 5 `comp_len` 33 | 1 valid, 4 corrupt, `--strict` 3 |
| `truncated_zero.bin` | 1 valid + 100 zero bytes | tail 100, state `zero`, `--strict` 0 |
| `truncated_erased.bin` | 1 valid + 100 `0xFF` bytes | tail 100, state `erased`, `--strict` 0 |
| `truncated_magic.bin` | 1 valid + 64-byte tail starting `AXL1` | tail flagged as torn record, `--strict` 3 |
| `truncated_partial_magic.bin` | 1 valid + `AX` | partial-magic torn tail, `--strict` 3 |
| `mixed.bin` | seq 10, non-record block, seq 12, duplicate seq 12 | 3 valid, gap `11`, duplicate `12`, `--strict` 3 |

Run the generator directly with:

```sh
python3 tests/fixtures/expdb/make_fixtures.py build/expdb-fixtures
```
