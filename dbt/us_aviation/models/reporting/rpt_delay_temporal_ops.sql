{{
    config(
        materialized = 'table',
        partition_by = {
            'field': 'flight_month_date',
            'data_type': 'date',
            'granularity': 'month'
        },
        cluster_by = ['dep_time_of_day_order', 'day_of_week', 'carrier_code']
    )
}}

-- GRAIN       : Satu baris = satu flight_month_date × day_of_week × is_federal_holiday × dep_time_of_day × carrier_id
-- DASHBOARD   : Dashboard 5 — Delay Root Cause, Cancellation & Time-of-Day Operations

with base as (

    select
        dd.first_day_of_month as flight_month_date,
        dd.year,
        dd.quarter,
        dd.quarter_label,
        dd.month,
        dd.month_name,
        dd.month_name_short,
        dd.season,
        dd.covid_period,

        dd.day_of_week,
        dd.day_of_week_name,
        dd.day_of_week_name_short,
        dd.is_weekend,
        dd.is_weekday,
        dd.is_federal_holiday,

        f.dep_time_of_day,
        case f.dep_time_of_day
            when 'Early Morning (5-9am)' then 1
            when 'Morning (9am-12pm)' then 2
            when 'Afternoon (12-3pm)' then 3
            when 'Late Afternoon (3-6pm)' then 4
            when 'Evening (6-9pm)' then 5
            when 'Night (9pm-12am)' then 6
            when 'Red-Eye (12-5am)' then 7
            else 8
        end as dep_time_of_day_order,

        f.carrier_id,
        dc.carrier_code,
        dc.airline_name,
        dc.carrier_type,
        dc.is_big4_carrier,

        -- Volume & status (additive)
        count(f.flight_id) as total_scheduled_flights,
        countif(f.is_cancelled = false) as total_operated_flights,
        countif(f.is_cancelled = true) as total_cancelled_flights,
        countif(f.is_on_time = true and f.is_cancelled = false) as total_on_time_flights,
        countif(f.is_dep_delayed = true and f.is_cancelled = false) as total_dep_delayed_flights,
        countif(f.is_arr_delayed = true and f.is_cancelled = false) as total_arr_delayed_flights,
        countif(f.arr_delay_minutes is not null and f.is_cancelled = false) as flights_with_valid_arr_delay,
        countif(f.dep_delay_minutes is not null and f.is_cancelled = false) as flights_with_valid_dep_delay,

        -- Distribusi delay_severity
        countif(f.delay_severity = 'Early') as early_flights,
        countif(f.delay_severity = 'On Time') as on_time_within_15_flights,
        countif(f.delay_severity = 'Minor Delay') as minor_delay_flights,
        countif(f.delay_severity = 'Moderate Delay') as moderate_delay_flights,
        countif(f.delay_severity = 'Severe Delay') as severe_delay_flights,
        countif(f.delay_severity = 'Extreme Delay') as extreme_delay_flights,
        countif(f.delay_severity in ('Severe Delay', 'Extreme Delay')) as severe_and_extreme_delay_flights,

        -- Breakdown alasan pembatalan
        countif(f.cancellation_code = 'A') as cancelled_carrier_flights,
        countif(f.cancellation_code = 'B') as cancelled_weather_flights,
        countif(f.cancellation_code = 'C') as cancelled_nas_flights,
        countif(f.cancellation_code = 'D') as cancelled_security_flights,

        -- Delay cause minutes (selaras dengan dim_delay_cause.fact_column_name)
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
        sum(coalesce(f.total_cause_minutes, 0)) as total_cause_minutes,

        -- Primary delay cause event counts
        countif(f.primary_delay_cause = 'Carrier') as primary_carrier_delay_flights,
        countif(f.primary_delay_cause = 'Late Aircraft') as primary_late_aircraft_delay_flights,
        countif(f.primary_delay_cause = 'NAS') as primary_nas_delay_flights,
        countif(f.primary_delay_cause = 'Weather') as primary_weather_delay_flights,
        countif(f.primary_delay_cause = 'Security') as primary_security_delay_flights,
        countif(f.primary_delay_cause = 'Unattributed') as primary_unattributed_delay_flights,

        -- Sum durasi delay & schedule padding / buffer
        sum(if(f.is_cancelled = false, f.dep_delay_minutes, null)) as sum_dep_delay_minutes,
        sum(if(f.is_cancelled = false, f.arr_delay_minutes, null)) as sum_arr_delay_minutes_all,
        sum(if(f.is_arr_delayed = true and f.is_cancelled = false, f.arr_delay_minutes, null)) as sum_arr_delay_minutes_delayed,

        sum(
            if(
                f.is_cancelled = false
                and f.scheduled_elapsed_minutes is not null
                and f.actual_elapsed_minutes is not null,
                f.scheduled_elapsed_minutes,
                null
            )
        ) as sum_scheduled_elapsed_minutes,
        sum(
            if(
                f.is_cancelled = false
                and f.scheduled_elapsed_minutes is not null
                and f.actual_elapsed_minutes is not null,
                f.actual_elapsed_minutes,
                null
            )
        ) as sum_actual_elapsed_minutes,
        countif(
            f.is_cancelled = false
            and f.scheduled_elapsed_minutes is not null
            and f.actual_elapsed_minutes is not null
        ) as valid_elapsed_flights,
        sum(if(f.is_cancelled = false, f.air_time_minutes, null)) as sum_air_time_minutes,
        countif(f.is_cancelled = false and f.air_time_minutes is not null) as valid_air_time_flights

    from {{ ref('fact_flights') }} f

    inner join {{ ref('dim_date') }} dd
        on f.date_key = dd.date_key

    left join {{ ref('dim_carrier') }} dc
        on f.carrier_id = dc.carrier_id

    group by
        dd.first_day_of_month,
        dd.year,
        dd.quarter,
        dd.quarter_label,
        dd.month,
        dd.month_name,
        dd.month_name_short,
        dd.season,
        dd.covid_period,
        dd.day_of_week,
        dd.day_of_week_name,
        dd.day_of_week_name_short,
        dd.is_weekend,
        dd.is_weekday,
        dd.is_federal_holiday,
        f.dep_time_of_day,
        dep_time_of_day_order,
        f.carrier_id,
        dc.carrier_code,
        dc.airline_name,
        dc.carrier_type,
        dc.is_big4_carrier

),

final as (

    select
        *,

        round(
            safe_divide(total_on_time_flights, flights_with_valid_arr_delay) * 100,
            2
        ) as otp_rate_pct,

        round(
            safe_divide(total_dep_delayed_flights, flights_with_valid_dep_delay) * 100,
            2
        ) as dep_delay_rate_pct,

        round(
            safe_divide(total_arr_delayed_flights, flights_with_valid_arr_delay) * 100,
            2
        ) as arr_delay_rate_pct,

        round(
            safe_divide(total_cancelled_flights, total_scheduled_flights) * 100,
            2
        ) as cancellation_rate_pct,

        round(
            safe_divide(severe_and_extreme_delay_flights, flights_with_valid_arr_delay) * 100,
            2
        ) as severe_extreme_delay_rate_pct,

        -- Proporsi controllability & domino/cascade delay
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

        -- Rata-rata durasi & efisiensi jadwal
        round(
            safe_divide(sum_dep_delay_minutes, flights_with_valid_dep_delay),
            2
        ) as avg_dep_delay_minutes,

        round(
            safe_divide(sum_arr_delay_minutes_all, flights_with_valid_arr_delay),
            2
        ) as avg_arr_delay_minutes_all,

        round(
            safe_divide(sum_arr_delay_minutes_delayed, total_arr_delayed_flights),
            2
        ) as avg_arr_delay_minutes_delayed_only,

        round(
            safe_divide(sum_scheduled_elapsed_minutes, valid_elapsed_flights),
            2
        ) as avg_scheduled_elapsed_minutes,

        round(
            safe_divide(sum_actual_elapsed_minutes, valid_elapsed_flights),
            2
        ) as avg_actual_elapsed_minutes,

        round(
            safe_divide(
                sum_actual_elapsed_minutes - sum_scheduled_elapsed_minutes,
                valid_elapsed_flights
            ),
            2
        ) as avg_schedule_buffer_variance_minutes,

        round(
            safe_divide(sum_actual_elapsed_minutes, sum_scheduled_elapsed_minutes),
            4
        ) as schedule_efficiency_ratio,

        round(
            safe_divide(sum_air_time_minutes, valid_air_time_flights),
            2
        ) as avg_air_time_minutes

    from base

)

select * from final
