# frozen_string_literal: true

# A finding outlives its page, which the nightly prune deletes: page_id becomes NULL. Two findings of the
# same check on two deleted pages are not duplicates, but the old index refused them and the prune failed.
# Findings of the whole site never had a page: they keep an index of their own.
class LetFindingsOutliveTheirPage < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  OLD_INDEX = "index_seo_issues_on_site_id_and_check_key_and_page_id"
  PAGE_INDEX = "index_seo_issues_unique_per_page"
  SITE_INDEX = "index_seo_issues_unique_per_site"

  # The checks with `scope: :site` in Seo::Check. Equalities instead of IN: the dump of IN changes on reload.
  SITE_CHECKS = %w[sitemap_unreachable robots_unreachable duplicate_title duplicate_meta_description
                   hreflang_not_reciprocal hreflang_missing_x_default].freeze

  def up
    site_wide = SITE_CHECKS.map { |key| "check_key = '#{key}'" }.join(" OR ")
    add_index :seo_issues, %i[site_id check_key page_id], unique: true, where: "page_id IS NOT NULL",
              name: PAGE_INDEX, algorithm: :concurrently, if_not_exists: true
    add_index :seo_issues, %i[site_id check_key], unique: true, where: "page_id IS NULL AND (#{site_wide})",
              name: SITE_INDEX, algorithm: :concurrently, if_not_exists: true
    remove_index :seo_issues, name: OLD_INDEX, algorithm: :concurrently, if_exists: true
  end

  # Fails, on purpose, once two findings have lost their page: no row is deleted to go back.
  def down
    add_index :seo_issues, %i[site_id check_key page_id], unique: true, nulls_not_distinct: true,
              name: OLD_INDEX, algorithm: :concurrently, if_not_exists: true
    remove_index :seo_issues, name: PAGE_INDEX, algorithm: :concurrently, if_exists: true
    remove_index :seo_issues, name: SITE_INDEX, algorithm: :concurrently, if_exists: true
  end
end
