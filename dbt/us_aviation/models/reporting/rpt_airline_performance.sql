{{
    config(
        materialized = 'table',
        partition_by = {
            'field': 'flight_month_date',
            'data_type': 'date',
            'granularity': 'month'
        },
        cluster_by = ['carrier_code', 'carrier_type']
    )
}}

-- GRAIN       : Satu baris = satu flight_month_date × carrier_id × route_distance_category
-- DASHBOARD   : Dashboard 2 — Airline Performance & Benchmarking Scorecard

with month_dates as (

    select
        date_key as flight_date_key,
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

route_distance_lookup as (

    -- Deduplikasi dim_route per route_key agar join tidak menggandakan baris
    select
        route_key,
        any_value(route_distance_category) as route_distance_category
    from {{ ref('dim_route') }}
    group by route_key

),

flight_monthly_agg as (

    -- Early aggregation sebelum join ke dimensi untuk efisiensi scan BigQuery
    select
        date_trunc(f.flight_date, month) as flight_month_date,
        f.carrier_id,
        coalesce(
            dr.route_distance_category,
            case
                when f.distance_miles is null then 'Unknown'
                when f.distance_miles < 250 then 'Short-Haul (<250mi)'
                when f.distance_miles < 750 then 'Medium-Haul (250-750mi)'
                when f.distance_miles < 1500 then 'Long-Haul (750-1500mi)'
                else 'Ultra Long-Haul (>1500mi)'
            end
        ) as route_distance_category,

        -- Volume & status (additive)
        count(f.flight_id) as total_scheduled_flights,
        countif(f.is_cancelled = false) as total_operated_flights,
        countif(f.is_cancelled = true) as total_cancelled_flights,
        countif(f.is_on_time = true and f.is_cancelled = false) as total_on_time_flights,
        countif(f.is_arr_delayed = true and f.is_cancelled = false) as total_delayed_flights,
        countif(f.arr_delay_minutes is not null and f.is_cancelled = false) as flights_with_valid_arr_delay,
        countif(f.dep_delay_minutes is not null and f.is_cancelled = false) as flights_with_valid_dep_delay,

        -- Distribusi delay_severity (untuk 100% stacked bar per maskapai)
        countif(f.delay_severity = 'Early') as early_flights,
        countif(f.delay_severity = 'On Time') as on_time_within_15_flights,
        countif(f.delay_severity = 'Minor Delay') as minor_delay_flights,
        countif(f.delay_severity = 'Moderate Delay') as moderate_delay_flights,
        countif(f.delay_severity = 'Severe Delay') as severe_delay_flights,
        countif(f.delay_severity = 'Extreme Delay') as extreme_delay_flights,

        -- Breakdown alasan pembatalan
        countif(f.cancellation_code = 'A') as cancelled_carrier_flights,
        countif(f.cancellation_code = 'B') as cancelled_weather_flights,
        countif(f.cancellation_code = 'C') as cancelled_nas_flights,
        countif(f.cancellation_code = 'D') as cancelled_security_flights,

        -- Sum durasi delay (additive untuk re-aggregasi rata-rata di BI)
        sum(if(f.is_cancelled = false, f.dep_delay_minutes, null)) as sum_dep_delay_minutes,
        sum(if(f.is_cancelled = false, f.arr_delay_minutes, null)) as sum_arr_delay_minutes_all,
        sum(if(f.is_arr_delayed = true and f.is_cancelled = false, f.arr_delay_minutes, null)) as sum_arr_delay_minutes_delayed,

        -- Breakdown menit penyebab delay
        sum(coalesce(f.carrier_delay_minutes, 0)) as total_carrier_delay_minutes,
        sum(coalesce(f.late_aircraft_delay_minutes, 0)) as total_late_aircraft_delay_minutes,
        sum(coalesce(f.nas_delay_minutes, 0)) as total_nas_delay_minutes,
        sum(coalesce(f.weather_delay_minutes, 0)) as total_weather_delay_minutes,
        sum(coalesce(f.security_delay_minutes, 0)) as total_security_delay_minutes,
        sum(
            coalesce(f.nas_delay_minutes, 0)
            + coalesce(f.weather_delay_minutes, 0)
            + coalesce(f.security_delay_minutes, 0)
        ) as total_external_delay_minutes,
        sum(coalesce(f.total_cause_minutes, 0)) as total_cause_minutes

    from {{ ref('fact_flights') }} f

    left join route_distance_lookup dr
        on f.route_key = dr.route_key

    group by
        flight_month_date,
        f.carrier_id,
        route_distance_category

),

enriched as (

    select
        md.flight_date_key,
        fma.flight_month_date,
        md.year,
        md.quarter,
        md.quarter_label,
        md.month,
        md.month_name,
        md.month_name_short,
        md.season,
        md.covid_period,

        fma.carrier_id,
        dc.carrier_code,
        dc.airline_name,
        dc.carrier_type,
        dc.is_big4_carrier,
        dc.is_major_carrier,

        fma.route_distance_category,

        fma.total_scheduled_flights,
        fma.total_operated_flights,
        fma.total_cancelled_flights,
        fma.total_on_time_flights,
        fma.total_delayed_flights,
        fma.flights_with_valid_arr_delay,
        fma.flights_with_valid_dep_delay,

        fma.early_flights,
        fma.on_time_within_15_flights,
        fma.minor_delay_flights,
        fma.moderate_delay_flights,
        fma.severe_delay_flights,
        fma.extreme_delay_flights,

        fma.cancelled_carrier_flights,
        fma.cancelled_weather_flights,
        fma.cancelled_nas_flights,
        fma.cancelled_security_flights,

        fma.sum_dep_delay_minutes,
        fma.sum_arr_delay_minutes_all,
        fma.sum_arr_delay_minutes_delayed,

        fma.total_carrier_delay_minutes,
        fma.total_late_aircraft_delay_minutes,
        fma.total_nas_delay_minutes,
        fma.total_weather_delay_minutes,
        fma.total_security_delay_minutes,
        fma.total_external_delay_minutes,
        fma.total_cause_minutes,

        -- Benchmark industri bulanan
        round(
            safe_divide(
                sum(fma.total_on_time_flights) over (partition by fma.flight_month_date),
                sum(fma.flights_with_valid_arr_delay) over (partition by fma.flight_month_date)
            ) * 100,
            2
        ) as industry_otp_rate_pct,

        round(
            safe_divide(
                sum(fma.total_cancelled_flights) over (partition by fma.flight_month_date),
                sum(fma.total_scheduled_flights) over (partition by fma.flight_month_date)
            ) * 100,
            2
        ) as industry_cancellation_rate_pct

    from flight_monthly_agg fma

    inner join month_dates md
        on fma.flight_month_date = md.flight_month_date

    left join {{ ref('dim_carrier') }} dc
        on fma.carrier_id = dc.carrier_id

),

final as (

    select
        *,

        round(
            safe_divide(total_on_time_flights, flights_with_valid_arr_delay) * 100,
            2
        ) as otp_rate_pct,

        round(
            safe_divide(total_delayed_flights, flights_with_valid_arr_delay) * 100,
            2
        ) as delayed_rate_pct,

        round(
            safe_divide(total_cancelled_flights, total_scheduled_flights) * 100,
            2
        ) as cancellation_rate_pct,

        round(
            safe_divide(total_on_time_flights, flights_with_valid_arr_delay) * 100
            - industry_otp_rate_pct,
            2
        ) as otp_vs_industry_diff_pct,

        round(
            safe_divide(sum_dep_delay_minutes, flights_with_valid_dep_delay),
            2
        ) as avg_dep_delay_minutes,

        round(
            safe_divide(sum_arr_delay_minutes_all, flights_with_valid_arr_delay),
            2
        ) as avg_arr_delay_minutes_all,

        round(
            safe_divide(sum_arr_delay_minutes_delayed, total_delayed_flights),
            2
        ) as avg_arr_delay_minutes_delayed_only,

        round(
            safe_divide(total_carrier_delay_minutes, total_cause_minutes) * 100,
            2
        ) as direct_controllable_delay_share_pct,

        round(
            safe_divide(total_late_aircraft_delay_minutes, total_cause_minutes) * 100,
            2
        ) as cascade_delay_share_pct,

        round(
            safe_divide(total_external_delay_minutes, total_cause_minutes) * 100,
            2
        ) as external_delay_share_pct,

        case
            when total_cancelled_flights = 0 then 'No Cancellations'
            when greatest(
                cancelled_carrier_flights,
                cancelled_weather_flights,
                cancelled_nas_flights,
                cancelled_security_flights
            ) = 0 then 'Unknown'
            when cancelled_carrier_flights >= greatest(
                cancelled_weather_flights,
                cancelled_nas_flights,
                cancelled_security_flights
            ) then 'Carrier'
            when cancelled_weather_flights >= greatest(
                cancelled_carrier_flights,
                cancelled_nas_flights,
                cancelled_security_flights
            ) then 'Weather'
            when cancelled_nas_flights >= greatest(
                cancelled_carrier_flights,
                cancelled_weather_flights,
                cancelled_security_flights
            ) then 'National Air System'
            else 'Security'
        end as top_cancellation_reason

    from enriched

)

select * from final
