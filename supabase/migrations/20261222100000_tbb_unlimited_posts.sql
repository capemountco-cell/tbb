-- "No daily limit" in the app is stored as 1000 posts a day.
alter table tbb_settings drop constraint if exists tbb_settings_max_posts_per_day_check;
alter table tbb_settings add constraint tbb_settings_max_posts_per_day_check check (max_posts_per_day between 0 and 1000);
