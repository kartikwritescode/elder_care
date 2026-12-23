-- Migration: 20261223000000_enable_mood_realtime.sql
-- Ensures public.mood_tracking is included in the supabase_realtime publication
-- so caregivers receive instant postgres_changes updates when a care receiver
-- submits or updates their mood.

DO $$
BEGIN
  IF to_regclass('public.mood_tracking') IS NOT NULL
     AND EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime')
     AND NOT EXISTS (
       SELECT 1
       FROM pg_publication_tables
       WHERE pubname = 'supabase_realtime'
         AND schemaname = 'public'
         AND tablename = 'mood_tracking'
     )
  THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.mood_tracking;
  END IF;
END $$;
