# Development

Run these commands from this directory:

```sh
bundle install
bundle exec rake
(cd gems/verifiabl-issuer && bundle exec gem build verifiabl-issuer.gemspec)
bundle exec ruby script/packed_gem_check.rb
```

The token store tests that share tokens between processes need Redis. They skip unless
`REDIS_URL` is set; CI sets it. The tests use and clean up their own keys, so a spare database
on a local server works:

```sh
REDIS_URL=redis://127.0.0.1:6379/15 bundle exec rake test
```

## Shared transport

`shared/transport/` holds the OAuth, retry and deadline transport that every gem builds in. Its
code is written in the `VerifiablTransport` module. `script/sync_transport.rb` copies it into each
gem's `lib/verifiabl/<gem>/transport/`, renaming the module to the gem's own namespace, such as
`Verifiabl::Issuer::Transport`. Each gem therefore packages its own copy, and two gems at
different versions never share a constant. The copies are checked in so `gem build` packages
them as they are.

After you edit `shared/transport/`, regenerate the copies:

```sh
bundle exec ruby script/sync_transport.rb
```

The default Rake task fails when a copy differs from its source. `shared/test/` tests the shared
code with stand-in error classes; each gem's tests cover its copy and its error mapping.

## Generated API reference

The public API reference is generated with the pinned [YARD](https://yardoc.org/) dependency. The RBS
signature defines the supported public surface, and YARD supplies documentation from the Ruby source.
Generate the deterministic catalogue with:

```sh
bundle exec ruby script/api_reference.rb
```

The command replaces `generated/api/ruby.json`. The catalogue is checked in so the customer docs can
import an exact SDK revision without running Ruby or accessing this repository at build time. The
default Rake task runs the non-mutating freshness check; it can also be run directly:

```sh
bundle exec ruby script/api_reference.rb --check
```
