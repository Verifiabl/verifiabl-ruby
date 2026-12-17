# Changelog

All notable changes to the Verifiabl Ruby SDK will be documented in this file.

## [Unreleased]

## [1.4.0] - 2026-12-17

### Added

- `nz.payslip.v2` payslips take `non_taxable_allowances`, for allowances that
  are not taxable and are not reimbursing payments. They are not part of
  `gross`.
- `ApiError` and `AuthError` have `retry_after`, the delay in seconds that the
  server asked for in `Retry-After`.

## [1.3.0] - 2026-12-09

### Changed

- Branded barcodes use updated brand colours, with smaller corner radii.
  `build_barcode_svg` and `build_barcode_png` output is different from
  1.2.0. QR modules, sizes, quiet zone and error correction do not change.
- The client retries the OAuth token request on 408, 429, 5xx and network
  faults. These retries count against `max_retries` and `timeout`. With
  `token_store:`, only the process that holds the fetch claim retries, and
  other processes wait for it.
- The client skips a retry if its wait would end after `timeout`. The call
  raises the last error, for example `ApiError` or `TransportError`. Before,
  it waited and raised `TimeoutError`.
- If the adapter times out the token request, waiting calls raise `AuthError`
  with no status. Before, they raised `TimeoutError`.
- TLS failures and malformed HTTP responses from the default transport raise
  `TransportError` on issuer requests, and the client retries them. On the
  token request they raise `AuthError`. Before, they raised the original
  error, for example `OpenSSL::SSL::SSLError`.
- `request_id` comes only from the `X-Request-Id` header. Give it to
  Verifiabl support.
- `token_url` accepts `auth.staging.verifiabl.io`, and `*.localhost` names
  for development.

### Fixed

- If the token endpoint does not respond, concurrent calls share one token
  request. The client gives it a 10-second budget and passes the budget to the
  adapter as `timeout:`. The adapter enforces its I/O timeouts, so the client
  does not stop the request itself. With `token_store:`, the fetch claim lasts
  10 seconds.
- If the connection closes before the body reaches its `Content-Length`, the
  client treats it as a network fault. Before, it used the short body.
- TLS and protocol error messages name only the error class. Before, the
  message could contain bytes from the response.
- The client rejects an access token that is not visible ASCII, with
  `AuthError`. Before, the client put it in the `Authorization` header, where
  it could split or corrupt the header.
- An `issuer_base_url` or `token_url` that cannot be parsed raises
  `ArgumentError` with no cause. Before, the cause could contain the URL and
  its credentials.

## [1.2.0] - 2026-11-03

### Added

- AU2 `leave_balances`: `annual`, `personal` and `long_service`, each with its
  accrual this period, as `{amount:, unit:}` with `unit` from
  `PayslipCodes::Australian::LEAVE_BALANCE_UNITS` (`hours`, `days` or
  `weeks`). Needs an API that accepts AU2 leave balances.

## [1.1.1] - 2026-10-28

### Added

- Each released gem has a GitHub build-provenance attestation, made before
  publication. The README's "Verifying a release" section shows how to check
  a downloaded gem with `gh attestation verify`.

### Changed

- The README section on `token_store:` now links to the documentation for
  store choice and limits. It no longer recommends Solid Cache with Redis
  and Memcached, and no longer tells Memcached users to set an
  `error_handler:`.

## [1.1.0] - 2026-10-23

### Added

- `Configuration` accepts `token_store:`, a cache that worker processes
  share, such as `Rails.cache`. The processes then use one OAuth token
  instead of one each. The client encrypts each token with a key derived
  from the client secret before it stores the token. When the stored token
  is missing or due, one process fetches a new token. The other processes
  use their current token or wait for the new token. The client does not
  replace a token that the API rejects less than one minute after its
  fetch. A store failure counts as a miss. `on_error` gets it as an event
  with only `token_store:` (`:read`, `:write` or `:claim`) and `error:`.

### Changed

- The OAuth token request has its own 10-second limit within the request's
  `timeout:` budget.
- The README now links to the documentation at docs.verifiabl.io instead of
  repeating it.

## [1.0.1] - 2026-10-20

### Changed

- AU2 and NZ2 codes may be Symbols, such as `currency: :AUD` or
  `type: :lump_sum`. The gem converts them to Strings before its checks, so
  every check treats both forms alike. Amounts must still be Strings.

### Fixed

- An AU2 earnings line with `type: :lump_sum` (a Symbol) and no
  `lump_sum_type` now raises `ArgumentError`, as the String form already did.
  1.0.0 sent it without the code.

## [1.0.0] - 2026-10-19

First stable release. The public API now follows Semantic Versioning.

### Changed

- **Breaking:** an AU2 `lump_sum` earnings line without a `lump_sum_type` now
  raises `ArgumentError` before sending. The API still accepts the line from
  older SDK versions. To migrate, send a `lump_sum_type` from
  `PayslipCodes::Australian::LUMP_SUM_TYPES` on each lump sum.

- `PayslipCodes::Australian::BASE_RATE_PERIODS` and
  `PayslipCodes::NewZealand::BASE_RATE_PERIODS` both list every period a
  payslip prints a rate in: `hour`, `day`, `week`, `fortnight`, `month` and
  `year`.

### Added

- AU2 `superannuation` lines accept `contribution_type: "other"`, for an
  employer contribution that is not SG, RESC or salary sacrifice, such as an
  award or agreement rate above SG. `resc` excludes salary sacrifice, which has
  its own `salary_sacrifice` line.

## [0.6.0] - 2026-10-13

### Changed

- **Breaking:** AU2 and NZ2 payloads replace `hourly` and `annual_rate` with
  `base_rate`, the base rate the payslip prints apart from the earnings lines:
  `{amount: "450.00", per: "day"}`. `per` is one of
  `PayslipCodes::Australian::BASE_RATE_PERIODS` or
  `PayslipCodes::NewZealand::BASE_RATE_PERIODS`. AU takes `hour`, `day` or
  `year`; NZ also takes `week`. To migrate, send the printed annual rate as
  `base_rate` with `per: "year"`, and a printed hourly rate as `base_rate`
  with `per: "hour"`. Send hours and amounts only on `ordinary` earnings
  lines. The API still accepts the old fields from earlier SDK versions.

## [0.5.0] - 2026-10-09

### Added

- AU2 `lump_sum` earnings lines accept `lump_sum_type`
  (`PayslipCodes::Australian::LUMP_SUM_TYPES`: `a_redundancy` for STP lump sum
  A type R, `a_other` for A type T, `b`, `d` or `e`), and a new `etp` line takes
  `etp_type` (`PayslipCodes::Australian::ETP_TYPES`: `redundancy` for ETP code
  R, `other` for O, `redundancy_split` for S, `other_split` for P,
  `death_dependant` for D, `death_non_dependant` for N,
  `death_non_dependant_split` for B or `death_trustee` for T) and
  `etp_component` (`PayslipCodes::Australian::ETP_COMPONENTS`: `taxable` or
  `tax_free`). Send the taxable and tax-free components as separate `etp`
  lines; tax withheld from an ETP is part of `paygw`. Lump sum W stays
  `return_to_work`, and lump sum U stays `paid_leave` with
  `unused_on_termination`. The gem sends a `lump_sum` line without a type, and
  the API accepts that for now. It will require `lump_sum_type` before
  production, once every issuer is on an SDK release with the lump sum codes.

### Removed

- **Breaking:** removed `au.payslip.v1` and `nz.payslip.v1` registration
  validation. The gem no longer requires `period_start` for those schemas; it
  sends them like any other schema without a field tree, and the issuer API
  rejects them. Send `au.payslip.v2` instead, for example with
  `Verifiabl::Issuer.prepare_australian_v2_payslip`.
- **Breaking:** removed the P2 PII writer `Verifiabl::Issuer.format_pii`.
  Verifiabl now accepts only the AU2 and NZ2 PII formats from issuers. Use
  `prepare_australian_v2_payslip` or `prepare_new_zealand_v2_payslip`, or for
  low-level use `format_australian_pii` or `format_new_zealand_pii` with
  `encrypt_pii`. Payslips already issued with P1 or P2 still verify.

## [0.4.0] - 2026-10-07

- Add `layout: :horizontal` to local SVG and PNG rendering, with the QR on the
  left, a 7-unit white gap and an opaque light-tinted brand panel on the right.
  SVG minimum/default width is 940; PNG supports 940, 1410, 1880 and 2820 pixels
  (default 1410). Vertical stays the default with unchanged output.
- Qualify horizontal SVG bytes, PNG pixels and QR metadata against Node and .NET,
  including independent digital decoding.

## [0.3.0] - 2026-10-04

- Accept an `other` earnings line in AU2 and NZ2 payslips, for a pay code that
  fits no other earnings type.

## [0.2.0] - 2026-10-04

- Add `four_weekly` and `semi_monthly` to the AU2 `PAY_FREQUENCIES`.

## [0.1.0] - 2026-09-30

- First stable release of the Ruby issuer SDK. Keep the AU/NZ v2 preparation
  helpers, registration and QR rendering behaviour from the release candidates.
- Clarify that the verifier currently interprets AU2 and NZ2 as structured PII
  only for `au.payslip.v2` and `nz.payslip.v2`. Future non-PII schemas need an
  explicit verifier reader update before issuance.

## [0.1.0-rc.5] - 2026-09-29

- Add `prepare_australian_v2_payslip` and `prepare_new_zealand_v2_payslip`
  to keep each jurisdiction's PII profile, v2 registration and encrypted
  ciphertext together. Prepared registration and barcode outputs are independent
  copies; API-managed requests omit the caller reference.
- Use remaining-budget I/O timeouts and deadline-aware token-lock waits instead
  of asynchronously interrupting HTTP transports. Built-in Net::HTTP I/O
  timeouts are per operation, not a strict end-to-end wall-clock limit.

## [0.1.0-rc.4] - 2026-09-28

- **Breaking:** AU2 and NZ2 amounts, rates and quantities are now plain decimal Strings, for
  example `gross: "1234.56"`, instead of `{value:, display:}` hashes. `display` is removed. The SDK
  rejects any other value, including an `Integer`, `Float` or `BigDecimal`, before transport and sends
  each String exactly as given.
- **Breaking:** remove `Verifiabl::Issuer.payslip_number`.
- **Breaking:** `currency` is required for `au.payslip.v2` and `nz.payslip.v2`, and
  `SUPPORTED_V2_CURRENCIES` now lists the 155 current ISO 4217 currency codes instead of ten codes.
  Fund codes and codes with no minor unit (for example `XAU`, `XTS`, `XXX`) are excluded, because
  wages are paid in legal tender.
  v1 schemas are unchanged.

## [0.1.0-rc.3] - 2026-09-28

- Reject unlisted AU/NZ v2 non-PII fields (including nested fields) before transport;
  the API validates field values. Batch reports local field-guard errors per record.
- Add AU2 and NZ2 encrypted PII writers with structured address inputs, fixed eight-position
  output, jurisdiction-specific profile identifiers, and the shared 1024-byte limit.
- Add v2 schema identifiers, numeric `{ value, display? }` formatting from `Integer`, `Float`,
  `BigDecimal` or a decimal string, and the optional ten-currency allow-list, which registration
  enforces for `au.payslip.v2` and `nz.payslip.v2`.
- Make `period_start` optional for `au.payslip.v2` and `nz.payslip.v2` while retaining it for v1.
- **Breaking:** remove internal QR and scan-URL intermediate result types from
  the supported RBS surface. `Client` still accepts a custom `transport` for
  test doubles and HTTP adapters; timing and retry dependencies are internal.

## [0.1.0-rc.2] - 2026-09-17

- Add a direct RubyGems link to the customer documentation.
- Correct the installation instructions for the release candidate.

## [0.1.0-rc.1] - 2026-09-17

- Add the official Ruby issuer client for single and batch payslip registration, with OAuth token caching, safe retries, request deadlines, validation, and observability hooks.
- Add compatible PII encryption and Verifiabl v2 QR generation with SVG and PNG rendering using the official frame assets.
- Add runnable API-managed and self-managed issuance examples.
- Support Ruby 3.3 through Ruby 4.0 with checked RBS signatures.
