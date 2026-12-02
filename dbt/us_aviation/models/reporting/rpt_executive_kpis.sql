{{
    config(
        materialized = 'table',
        partition_by = {
            'field': 'flight_date',
            'data_type': 'date',
            'granularity': 'month'
        },
        cluster_by = ['carrier_type', 'is_big4_carrier']
    )
}}

-- GRAIN       : Satu baris = satu flight_date × carrier_type × is_big4_carrier
-- DASHBOARD   : Dashboard 1 — Executive Aviation Overview (Tren Nasional & Dampak COVID-19)

with route_chronic_lookup as (

    -- Deduplikasi dim_route per route_key agar join ke fact_flights tidak menggandakan baris
    select
        route_key,
        logical_or(is_chronic_delay_route) as is_chronic_delay_route
    from {{ ref('dim_route') }}
    group by route_key

),

base as (

    select
        -- Date dimension
        dd.date_key,
        f.flight_date,
        dd.year,
        dd.quarter,
        dd.quarter_label,
        dd.month,
        dd.month_name,
        dd.day,
        dd.season,
        dd.covid_period,

        -- Carrier dimension
        dc.carrier_type,
        dc.is_big4_carrier,

        -- Flight volume & status (additive)
        count(f.flight_id) as total_scheduled_flights,
        countif(f.is_cancelled = false) as total_operated_flights,
        countif(f.is_cancelled = true) as total_cancelled_flights,
        countif(f.is_on_time = true and f.is_cancelled = false) as total_on_time_flights,
        countif(f.is_arr_delayed = true and f.is_cancelled = false) as total_delayed_flights,
        countif(f.arr_delay_minutes is not null and f.is_cancelled = false) as flights_with_valid_arr_delay,

        -- Delay minutes & controllability breakdown (selaras dengan dim_delay_cause)
        sum(coalesce(f.total_cause_minutes, 0)) as total_delay_minutes,
        sum(coalesce(f.carrier_delay_minutes, 0)) as direct_carrier_delay_minutes,
        sum(coalesce(f.late_aircraft_delay_minutes, 0)) as indirect_late_aircraft_delay_minutes,
        sum(
            coalesce(f.nas_delay_minutes, 0)
            + coalesce(f.weather_delay_minutes, 0)
            + coalesce(f.security_delay_minutes, 0)
        ) as external_delay_minutes,
        sum(coalesce(f.weather_delay_minutes, 0)) as weather_delay_minutes,
        sum(coalesce(f.nas_delay_minutes, 0)) as nas_delay_minutes,
        sum(coalesce(f.security_delay_minutes, 0)) as security_delay_minutes,

        -- Chronic delay exposure
        countif(
            dr.is_chronic_delay_route = true
            and f.is_cancelled = false
        ) as flights_on_chronic_delay_routes,
        count(distinct if(
            dr.is_chronic_delay_route = true
            and f.is_cancelled = false,
            f.route_key,
            null
        )) as chronic_delay_route_count

    from {{ ref('fact_flights') }} f

    left join {{ ref('dim_date') }} dd
        on f.date_key = dd.date_key

    left join {{ ref('dim_carrier') }} dc
        on f.carrier_id = dc.carrier_id

    left join route_chronic_lookup dr
        on f.route_key = dr.route_key

    group by
        dd.date_key,
        f.flight_date,
        dd.year,
        dd.quarter,
        dd.quarter_label,
        dd.month,
        dd.month_name,
        dd.day,
        dd.season,
        dd.covid_period,
        dc.carrier_type,
        dc.is_big4_carrier

),

final as (

    select
        *,

        -- Rasio kinerja (skala 0–1 untuk format persentase di Power BI)
        round(
            safe_divide(total_operated_flights, total_scheduled_flights),
            4
        ) as operated_rate,

        round(
            safe_divide(total_cancelled_flights, total_scheduled_flights),
            4
        ) as cancellation_rate,

        round(
            safe_divide(total_on_time_flights, flights_with_valid_arr_delay),
            4
        ) as otp_rate,

        round(
            safe_divide(total_delayed_flights, flights_with_valid_arr_delay),
            4
        ) as delayed_rate,

        round(
            safe_divide(total_delay_minutes, 60),
            2
        ) as total_delay_hours,

        round(
            safe_divide(total_delay_minutes, total_operated_flights),
            2
        ) as avg_delay_minutes,

        round(
            safe_divide(flights_on_chronic_delay_routes, total_operated_flights),
            4
        ) as chronic_delay_route_exposure,

        -- Proporsi controllability penyebab delay (skala 0–1)
        round(
            safe_divide(direct_carrier_delay_minutes, total_delay_minutes),
            4
        ) as direct_delay_share,

        round(
            safe_divide(indirect_late_aircraft_delay_minutes, total_delay_minutes),
            4
        ) as indirect_delay_share,

        round(
            safe_divide(external_delay_minutes, total_delay_minutes),
            4
        ) as external_delay_share

    from base

)

select * from final
