{{
    config(
        materialized = 'table',
        partition_by = {
            'field': 'flight_month_date',
            'data_type': 'date',
            'granularity': 'month'
        },
        cluster_by = ['is_chronic_delay_route', 'carrier_code', 'route_key']
    )
}}

-- GRAIN       : Satu baris = satu flight_month_date × carrier_id × route_key
-- DASHBOARD   : Dashboard 4 — Route Performance & Chronic Delay Watchlist

with month_dates as (

    select
        first_day_of_month as flight_month_date,
        year,
        quarter,
        quarter_label,
        month,
        month_name,
        month_name_short,
        season,
        covid_period
    from {{ ref('dim_date') }}
    where is_month_start = true

),

route_dim as (

    -- Deduplikasi dim_route per route_key agar join aman dari baris ganda
    select
        route_key,
        any_value(origin_airport_code) as origin_airport_code,
        any_value(dest_airport_code) as dest_airport_code,
        any_value(origin_state_code) as origin_state_code,
        any_value(dest_state_code) as dest_state_code,
        any_value(is_interstate_route) as is_interstate_route,
        any_value(route_distance_category) as route_distance_category,
        max(route_distance_miles) as route_distance_miles,
        logical_or(is_chronic_delay_route) as is_ever_chronic_route
    from {{ ref('dim_route') }}
    group by route_key

),

flight_route_supp as (

    -- Early aggregation metrik jadwal, pembatalan, & durasi dari fact_flights
    select
        date_trunc(f.flight_date, month) as flight_month_date,
        f.carrier_id,
        f.route_key,

        count(f.flight_id) as total_scheduled_flights,
        countif(f.is_cancelled = true) as total_cancelled_flights,

        sum(if(f.is_cancelled = false, f.arr_delay_minutes, null)) as sum_arr_delay_minutes_all,
        sum(if(f.is_arr_delayed = true and f.is_cancelled = false, f.arr_delay_minutes, null)) as sum_arr_delay_minutes_delayed,

        sum(
            if(
                f.is_cancelled = false
                and f.actual_elapsed_minutes is not null
                and f.scheduled_elapsed_minutes is not null,
                f.scheduled_elapsed_minutes,
                null
            )
        ) as sum_scheduled_elapsed_minutes,

        sum(
            if(
                f.is_cancelled = false
                and f.actual_elapsed_minutes is not null
                and f.scheduled_elapsed_minutes is not null,
                f.actual_elapsed_minutes,
                null
            )
        ) as sum_actual_elapsed_minutes,

        sum(if(f.is_cancelled = false, f.air_time_minutes, null)) as sum_air_time_minutes,
        countif(f.is_cancelled = false and f.air_time_minutes is not null) as valid_air_time_flights

    from {{ ref('fact_flights') }} f
    group by
        flight_month_date,
        f.carrier_id,
        f.route_key

),

base as (

    select
        frm.flight_date_key,
        frm.flight_month_date,
        md.year,
        md.quarter,
        md.quarter_label,
        md.month,
        md.month_name,
        md.month_name_short,
        md.season,
        md.covid_period,

        frm.carrier_id,
        frm.carrier_code,
        dc.airline_name,
        dc.carrier_type,
        dc.is_big4_carrier,
        dc.is_major_carrier,

        frm.route_key,
        rd.origin_airport_code,
        rd.dest_airport_code,
        concat(rd.dest_airport_code, '-', rd.origin_airport_code) as reverse_route_key,
        concat(
            least(rd.origin_airport_code, rd.dest_airport_code),
            ' <-> ',
            greatest(rd.origin_airport_code, rd.dest_airport_code)
        ) as canonical_route_pair,

        frm.origin_airport_id,
        oa.airport_name as origin_airport_name,
        oa.city_name as origin_city_name,
        rd.origin_state_code,
        coalesce(oa.us_region, 'Other') as origin_us_region,
        coalesce(oa.is_major_hub, false) as origin_is_major_hub,

        frm.dest_airport_id,
        da.airport_name as dest_airport_name,
        da.city_name as dest_city_name,
        rd.dest_state_code,
        coalesce(da.us_region, 'Other') as dest_us_region,
        coalesce(da.is_major_hub, false) as dest_is_major_hub,

        rd.is_interstate_route,
        rd.route_distance_category,
        rd.route_distance_miles,
        frm.is_chronic_delay_route,
        rd.is_ever_chronic_route,

        -- Additive flight counts
        coalesce(frs.total_scheduled_flights, frm.total_operated_flights) as total_scheduled_flights,
        frm.total_operated_flights,
        coalesce(frs.total_cancelled_flights, 0) as total_cancelled_flights,
        frm.on_time_flights,
        frm.delayed_flights,
        frm.flights_with_valid_arr_delay,

        -- Additive delay cause totals
        frm.total_carrier_delay_min,
        frm.total_late_aircraft_delay_min,
        frm.total_nas_delay_min,
        frm.total_weather_delay_min,
        frm.total_security_delay_min,
        frm.total_delay_minutes,

        -- Additive elapsed & delay sums
        coalesce(frs.sum_arr_delay_minutes_all, 0) as sum_arr_delay_minutes_all,
        coalesce(frs.sum_arr_delay_minutes_delayed, 0) as sum_arr_delay_minutes_delayed,
        coalesce(frs.sum_scheduled_elapsed_minutes, 0) as sum_scheduled_elapsed_minutes,
        coalesce(frs.sum_actual_elapsed_minutes, 0) as sum_actual_elapsed_minutes,
        coalesce(frs.sum_air_time_minutes, 0) as sum_air_time_minutes,
        coalesce(frs.valid_air_time_flights, 0) as valid_air_time_flights,

        greatest(
            frm.total_carrier_delay_min,
            frm.total_late_aircraft_delay_min,
            frm.total_nas_delay_min,
            frm.total_weather_delay_min,
            frm.total_security_delay_min
        ) as max_cause_delay_min,

        round(
            safe_divide(frm.on_time_flights, frm.flights_with_valid_arr_delay) * 100,
            2
        ) as otp_rate_pct

    from {{ ref('fact_route_monthly') }} frm

    inner join month_dates md
        on frm.flight_month_date = md.flight_month_date

    left join route_dim rd
        on frm.route_key = rd.route_key

    left join {{ ref('dim_carrier') }} dc
        on frm.carrier_id = dc.carrier_id

    left join {{ ref('dim_airport') }} oa
        on frm.origin_airport_id = oa.airport_id

    left join {{ ref('dim_airport') }} da
        on frm.dest_airport_id = da.airport_id

    left join flight_route_supp frs
        on frm.flight_month_date = frs.flight_month_date
        and frm.carrier_id = frs.carrier_id
        and frm.route_key = frs.route_key

),

with_windows as (

    select
        *,

        round(
            safe_divide(
                sum(on_time_flights) over (
                    partition by carrier_id, route_key
                    order by flight_month_date
                    rows between 2 preceding and current row
                ),
                sum(flights_with_valid_arr_delay) over (
                    partition by carrier_id, route_key
                    order by flight_month_date
                    rows between 2 preceding and current row
                )
            ) * 100,
            2
        ) as otp_rate_3m_avg,

        lag(otp_rate_pct, 1) over (
            partition by carrier_id, route_key
            order by flight_month_date
        ) as otp_rate_prev_month,

        lag(otp_rate_pct, 12) over (
            partition by carrier_id, route_key
            order by flight_month_date
        ) as otp_rate_same_month_prev_year,

        sum(if(is_chronic_delay_route = true, 1, 0)) over (
            partition by carrier_id, route_key
        ) as total_chronic_months_for_carrier_route

    from base

),

reverse_lookup as (

    select
        flight_month_date,
        carrier_id,
        route_key,
        total_operated_flights as reverse_operated_flights,
        otp_rate_pct as reverse_otp_rate_pct
    from base

),

final as (

    select
        w.* except (max_cause_delay_min),

        rev.reverse_operated_flights,
        rev.reverse_otp_rate_pct,
        round(w.otp_rate_pct - rev.reverse_otp_rate_pct, 2) as directional_otp_gap_pct,

        round(
            safe_divide(w.delayed_flights, w.flights_with_valid_arr_delay) * 100,
            2
        ) as delayed_rate_pct,

        round(
            safe_divide(w.total_cancelled_flights, w.total_scheduled_flights) * 100,
            2
        ) as cancellation_rate_pct,

        round(w.otp_rate_pct - w.otp_rate_prev_month, 2) as otp_rate_mom_change,
        round(w.otp_rate_pct - w.otp_rate_same_month_prev_year, 2) as otp_rate_yoy_change,

        round(
            safe_divide(w.sum_arr_delay_minutes_all, w.flights_with_valid_arr_delay),
            2
        ) as avg_arr_delay_minutes_all,

        round(
            safe_divide(w.sum_arr_delay_minutes_delayed, w.delayed_flights),
            2
        ) as avg_arr_delay_minutes_delayed_only,

        round(
            safe_divide(w.sum_air_time_minutes, w.valid_air_time_flights),
            2
        ) as avg_air_time_minutes,

        round(
            safe_divide(w.sum_actual_elapsed_minutes, w.sum_scheduled_elapsed_minutes),
            4
        ) as schedule_efficiency_ratio,

        case
            when w.otp_rate_pct is null then 'No Operations / No Data'
            when w.otp_rate_pct >= 85 then 'Excellent (>=85%)'
            when w.otp_rate_pct >= 80 then 'Good (80-85%)'
            when w.otp_rate_pct >= 70 then 'Fair (70-80%)'
            when w.otp_rate_pct >= 60 then 'Poor (60-70%)'
            else 'Critical (<60%)'
        end as otp_performance_band,

        case
            when w.total_operated_flights = 0 then 'No Operations'
            when w.total_delay_minutes = 0 then 'No Delay'
            when (
                case when w.total_carrier_delay_min = w.max_cause_delay_min then 1 else 0 end
                + case when w.total_late_aircraft_delay_min = w.max_cause_delay_min then 1 else 0 end
                + case when w.total_nas_delay_min = w.max_cause_delay_min then 1 else 0 end
                + case when w.total_weather_delay_min = w.max_cause_delay_min then 1 else 0 end
                + case when w.total_security_delay_min = w.max_cause_delay_min then 1 else 0 end
            ) > 1 then 'Multiple Causes'
            when w.total_carrier_delay_min = w.max_cause_delay_min then 'Carrier'
            when w.total_late_aircraft_delay_min = w.max_cause_delay_min then 'Late Aircraft'
            when w.total_nas_delay_min = w.max_cause_delay_min then 'NAS'
            when w.total_weather_delay_min = w.max_cause_delay_min then 'Weather'
            when w.total_security_delay_min = w.max_cause_delay_min then 'Security'
            else 'Unknown'
        end as dominant_delay_cause

    from with_windows w

    left join reverse_lookup rev
        on w.flight_month_date = rev.flight_month_date
        and w.carrier_id = rev.carrier_id
        and w.reverse_route_key = rev.route_key

)

select * from final
