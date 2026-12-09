# List available recipes
default:
    @just --list

# Typecheck with Sorbet
sorbet:
    bundle exec srb tc

# Build the gem
build:
    gem build boba.gemspec

# Remove built gems
clean:
    rm -fr boba-*.gem

# Regenerate the DSL compiler manual
docs:
    bundle exec rake generate_dsl_documentation

# Regenerate gem RBIs
gem-rbis:
    bin/tapioca gems --no-doc --no-loc

# Bump to VERSION (e.g. 0.3.1), commit, tag, and push; the tag push publishes to RubyGems
release version:
    #!/usr/bin/env bash
    set -euo pipefail
    version="{{ version }}"
    tag="v$version"

    [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "version must look like X.Y.Z, got '$version'" >&2; exit 1; }
    [[ "$(git branch --show-current)" == "main" ]] || { echo "releases are cut from main" >&2; exit 1; }
    [[ -z "$(git status --porcelain)" ]] || { echo "working tree is not clean" >&2; exit 1; }
    git fetch --quiet --tags origin main
    [[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || { echo "main is not in sync with origin/main" >&2; exit 1; }
    ! git rev-parse --quiet --verify "refs/tags/$tag" >/dev/null || { echo "tag $tag already exists" >&2; exit 1; }

    previous="$(git describe --tags --abbrev=0)"
    current="$(ruby -r ./lib/boba/version -e 'print Boba::VERSION')"
    echo "Releasing $tag (currently $current). Changes since $previous:"
    git log --format='- %s' "$previous..HEAD"
    read -r -p "Push $tag and publish to RubyGems? [y/N] " answer
    [[ "$answer" == "y" ]] || { echo "aborted"; exit 1; }

    ruby -pi -e 'sub(/VERSION = ".*"/, %(VERSION = "'"$version"'"))' lib/boba/version.rb
    bundle install --quiet
    git commit --quiet -m "version $version" lib/boba/version.rb Gemfile.lock
    git tag -a "$tag" -m "$(git log --format='- %s' "$previous..HEAD")"
    git push --atomic origin HEAD "$tag"
