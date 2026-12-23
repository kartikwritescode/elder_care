-- ============================================================================
-- Phase: Location, Geofence & Steps Integrity Hardening
-- Covers: LOC-03 / LOC-06 (monotonic user_locations), GEO-06 (valid radius),
--         STP-03 (steps_data uniqueness).
-- NOTE: Apply via Supabase Dashboard SQL Editor or `supabase db push` from a
--       network that allows outbound Postgres TCP (5432/6543).
-- ============================================================================

-- 1. Monotonic updated_at guard on public.user_locations
--    Prevents older offline/queued events or stale getLastKnownPosition() fixes
--    from overwriting a newer coordinate.
CREATE OR REPLACE FUNCTION public.prevent_stale_user_location_overwrite()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF NEW.updated_at IS NOT NULL
     AND OLD.updated_at IS NOT NULL
     AND NEW.updated_at < OLD.updated_at THEN
    -- Keep the newer coordinate/updated_at, but still advance last_activity_at if newer.
    NEW.latitude := OLD.latitude;
    NEW.longitude := OLD.longitude;
    NEW.updated_at := OLD.updated_at;
    IF OLD.last_activity_at IS NOT NULL
       AND (NEW.last_activity_at IS NULL OR NEW.last_activity_at < OLD.last_activity_at) THEN
      NEW.last_activity_at := OLD.last_activity_at;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

DO $$
BEGIN
  IF to_regclass('public.user_locations') IS NOT NULL THEN
    DROP TRIGGER IF EXISTS trg_prevent_stale_user_location_overwrite ON public.user_locations;
    CREATE TRIGGER trg_prevent_stale_user_location_overwrite
      BEFORE UPDATE ON public.user_locations
      FOR EACH ROW
      EXECUTE FUNCTION public.prevent_stale_user_location_overwrite();
  END IF;
END;
$$;

-- 2. Valid Safe Zone radius constraint (50 m .. 10,000 m) on public.geofences
--    Added NOT VALID so any legacy out-of-range row doesn't fail migration;
--    clean up legacy rows and run VALIDATE CONSTRAINT afterwards.
DO $$
BEGIN
  IF to_regclass('public.geofences') IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM pg_constraint
      WHERE conname = 'geofences_radius_valid_check'
        AND conrelid = 'public.geofences'::regclass
    ) THEN
      ALTER TABLE public.geofences
        ADD CONSTRAINT geofences_radius_valid_check
        CHECK (radius >= 50 AND radius <= 10000) NOT VALID;
    END IF;
  END IF;
END;
$$;

-- 3. Ensure uniqueness on public.steps_data (user_id, date) for idempotent upserts.
DO $$
BEGIN
  IF to_regclass('public.steps_data') IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM pg_indexes
      WHERE schemaname = 'public'
        AND tablename = 'steps_data'
        AND indexdef ILIKE '%UNIQUE%'
        AND indexdef ILIKE '%user_id%'
        AND indexdef ILIKE '%date%'
    ) THEN
      CREATE UNIQUE INDEX IF NOT EXISTS steps_data_user_id_date_uidx
        ON public.steps_data (user_id, date);
    END IF;
  END IF;
END;
$$;
