
with base as (

    select
        -- date dimension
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

        -- carrier dimension
        dc.carrier_type,
        dc.is_big4_carrier,

        -- flight volume
        count(f.flight_id) as total_scheduled_flights,

        countif(f.is_cancelled = false) as total_operated_flights,

        countif(f.is_cancelled = true) as total_cancelled_flights,

        countif(
            f.is_on_time = true
            and f.is_cancelled = false
        ) as total_on_time_flights,

        sum(f.total_cause_minutes) as total_delay_minutes,

        countif(
            dr.is_chronic_delay_route = true
        ) as flights_on_chronic_delay_routes,

        count(distinct if(
            dr.is_chronic_delay_route = true,
            f.route_key,
            null
        )) as chronic_delay_route_count

    from {{ ref("fact_flights") }} f

    left join {{ ref("dim_date") }} dd
        on f.date_key = dd.date_key

    left join {{ ref("dim_carrier") }} dc
        on f.carrier_id = dc.carrier_id

    left join {{ ref("dim_route") }} dr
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

)

final as (
    select
        *,

        round(
            safe_divide(
                total_operated_flights,
                total_scheduled_flights
            ),
            2
        ) as operated_rate,

        round(
            safe_divide(
                total_cancelled_flights,
                total_scheduled_flights
            ),
            2
        ) as cancellation_rate,

        round(
            safe_divide(
                total_on_time_flights,
                total_operated_flights
            ),
            2
        ) as otp_rate,

        round(
            safe_divide(
                total_delay_minutes,
                60
            ),
            2
        ) as total_delay_hours,

        round(
            safe_divide(
                total_delay_minutes,
                total_operated_flights
            ),
            2
        ) as avg_delay_minutes,

        round(
            safe_divide(
                flights_on_chronic_delay_routes,
                total_operated_flights
            ),
            2
        ) as chronic_delay_route_exposure

    from base
)

select * from final
