#!/usr/bin/env bash
cd "$1" || exit 1
cat > src/slug.js <<'EOF'
const MAX = 60

/** A URL slug for a post title: lowercase ASCII words joined by hyphens, at most 60 characters. */
export function slugify(title) {
  const slug = title.normalize("NFKD").replace(/[̀-ͯ]/g, "")
    .toLowerCase().trim().replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "")
  return slug.length <= MAX ? slug : slug.slice(0, MAX).replace(/-[^-]*$/, "")
}
EOF
