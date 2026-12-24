-- Manual rollback for 202612240001_social_media_voice.sql.
-- Export/retain any user-uploaded media before running. This removes the feature data.
begin;

drop function if exists public.ab_get_post_counts(text[]);
drop function if exists public.ab_get_profile_reposts(uuid);
drop function if exists public.ab_set_repost_visibility(boolean);
drop function if exists public.ab_toggle_post_repost(text,text);
drop function if exists public.ab_toggle_post_like(text);
drop function if exists public.ab_can_view_reposts(uuid);

drop table if exists public.ab_post_comments cascade;
drop table if exists public.ab_post_bookmarks cascade;
drop table if exists public.ab_post_reposts cascade;
drop table if exists public.ab_post_likes cascade;
drop table if exists public.ab_post_media cascade;
drop table if exists public.ab_social_privacy cascade;

-- Storage bucket deletion is intentionally not automatic: Supabase refuses to
-- remove non-empty buckets, and silently deleting user media is undesirable.
commit;

-- After exporting or intentionally deleting objects from Storage, remove the
-- empty buckets manually from the Supabase dashboard (post-media, message-audio).
