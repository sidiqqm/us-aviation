{{
    config(
        materialized = 'table',
        partition_by = {
            'field': 'flight_month_date',
            'data_type': 'date',
            'granularity': 'month'
        },
        cluster_by = ['year', 'covid_period']
    )
}}

-- GRAIN       : Satu baris = satu flight_month_date (60 bulan: Jan 2019 – Dec 2023)
-- DASHBOARD   : Monthly Time-Series Trends, COVID-19 Recovery Tracking & Forecasting

with month_calendar as (

    -- Spine 60 bulan lengkap dari dim_date agar window MoM/YoY/rolling bebas gap
    select
        min(date_key) as flight_date_key,
        first_day_of_month as flight_month_date,
        format_date('%Y-%m', first_day_of_month) as year_month,
        year,
        quarter,
        quarter_label,
        month,
        month_name,
        month_name_short,
        season,
        covid_period,
        count(*) as days_in_month,
        countif(is_weekend = true) as weekend_days_in_month,
        countif(is_federal_holiday = true) as federal_holidays_in_month
    from {{ ref('dim_date') }}
    group by
        first_day_of_month,
        year,
        quarter,
        quarter_label,
        month,
        month_name,
        month_name_short,
        season,
        covid_period

),

monthly_flights as (

    -- Early aggregation per bulan dengan column pruning dari fact_flights
    select
        date_trunc(f.flight_date, month) as flight_month_date,

        -- Cakupan jaringan aktif
        count(distinct f.carrier_id) as active_carriers_count,
        count(distinct f.route_key) as active_routes_count,
        count(distinct f.origin_airport_id) as active_origin_airports_count,

        -- Volume & status (additive)
        count(f.flight_id) as total_scheduled_flights,
        countif(f.is_cancelled = false) as total_operated_flights,
        countif(f.is_cancelled = true) as total_cancelled_flights,
        countif(f.is_on_time = true and f.is_cancelled = false) as total_on_time_flights,
        countif(f.is_dep_delayed = true and f.is_cancelled = false) as total_dep_delayed_flights,
        countif(f.is_arr_delayed = true and f.is_cancelled = false) as total_arr_delayed_flights,
        countif(f.arr_delay_minutes is not null and f.is_cancelled = false) as flights_with_valid_arr_delay,
        countif(f.dep_delay_minutes is not null and f.is_cancelled = false) as flights_with_valid_dep_delay,
        countif(f.delay_severity in ('Severe Delay', 'Extreme Delay')) as severe_extreme_delay_flights,

        -- Alasan pembatalan
        countif(f.cancellation_code = 'A') as cancelled_carrier_flights,
        countif(f.cancellation_code = 'B') as cancelled_weather_flights,
        countif(f.cancellation_code = 'C') as cancelled_nas_flights,
        countif(f.cancellation_code = 'D') as cancelled_security_flights,

        -- Sum durasi delay & taxi (additive)
        sum(if(f.is_cancelled = false, f.dep_delay_minutes, null)) as sum_dep_delay_minutes,
        sum(if(f.is_cancelled = false, f.arr_delay_minutes, null)) as sum_arr_delay_minutes_all,
        sum(if(f.is_arr_delayed = true and f.is_cancelled = false, f.arr_delay_minutes, null)) as sum_arr_delay_minutes_delayed,
        sum(if(f.is_cancelled = false, f.taxi_out_minutes, null)) as sum_taxi_out_minutes,
        countif(f.taxi_out_minutes is not null and f.is_cancelled = false) as valid_taxi_out_flights,
        sum(if(f.is_cancelled = false, f.taxi_in_minutes, null)) as sum_taxi_in_minutes,
        countif(f.taxi_in_minutes is not null and f.is_cancelled = false) as valid_taxi_in_flights,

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
        sum(coalesce(f.total_cause_minutes, 0)) as total_delay_minutes

    from {{ ref('fact_flights') }} f
    group by flight_month_date

),

monthly_chronic_routes as (

    -- Status chronic delay aktual pada bulan berjalan dari fact_route_monthly
    select
        flight_month_date,
        countif(is_chronic_delay_route = true) as chronic_delay_carrier_route_count,
        count(distinct if(is_chronic_delay_route = true, route_key, null)) as chronic_delay_unique_routes_count,
        sum(if(is_chronic_delay_route = true, total_operated_flights, 0)) as flights_on_chronic_delay_routes
    from {{ ref('fact_route_monthly') }}
    group by flight_month_date

),

monthly_base as (

    select
        mc.flight_date_key,
        mc.flight_month_date,
        mc.year_month,
        mc.year,
        mc.quarter,
        mc.quarter_label,
        mc.month,
        mc.month_name,
        mc.month_name_short,
        mc.season,
        mc.covid_period,
        mc.days_in_month,
        mc.weekend_days_in_month,
        mc.federal_holidays_in_month,

        coalesce(mf.active_carriers_count, 0) as active_carriers_count,
        coalesce(mf.active_routes_count, 0) as active_routes_count,
        coalesce(mf.active_origin_airports_count, 0) as active_origin_airports_count,

        coalesce(mf.total_scheduled_flights, 0) as total_scheduled_flights,
        coalesce(mf.total_operated_flights, 0) as total_operated_flights,
        coalesce(mf.total_cancelled_flights, 0) as total_cancelled_flights,
        coalesce(mf.total_on_time_flights, 0) as total_on_time_flights,
        coalesce(mf.total_dep_delayed_flights, 0) as total_dep_delayed_flights,
        coalesce(mf.total_arr_delayed_flights, 0) as total_arr_delayed_flights,
        coalesce(mf.flights_with_valid_arr_delay, 0) as flights_with_valid_arr_delay,
        coalesce(mf.flights_with_valid_dep_delay, 0) as flights_with_valid_dep_delay,
        coalesce(mf.severe_extreme_delay_flights, 0) as severe_extreme_delay_flights,

        coalesce(mf.cancelled_carrier_flights, 0) as cancelled_carrier_flights,
        coalesce(mf.cancelled_weather_flights, 0) as cancelled_weather_flights,
        coalesce(mf.cancelled_nas_flights, 0) as cancelled_nas_flights,
        coalesce(mf.cancelled_security_flights, 0) as cancelled_security_flights,

        coalesce(mf.sum_dep_delay_minutes, 0) as sum_dep_delay_minutes,
        coalesce(mf.sum_arr_delay_minutes_all, 0) as sum_arr_delay_minutes_all,
        coalesce(mf.sum_arr_delay_minutes_delayed, 0) as sum_arr_delay_minutes_delayed,
        coalesce(mf.sum_taxi_out_minutes, 0) as sum_taxi_out_minutes,
        coalesce(mf.valid_taxi_out_flights, 0) as valid_taxi_out_flights,
        coalesce(mf.sum_taxi_in_minutes, 0) as sum_taxi_in_minutes,
        coalesce(mf.valid_taxi_in_flights, 0) as valid_taxi_in_flights,

        coalesce(mf.total_carrier_delay_minutes, 0) as total_carrier_delay_minutes,
        coalesce(mf.total_late_aircraft_delay_minutes, 0) as total_late_aircraft_delay_minutes,
        coalesce(mf.total_nas_delay_minutes, 0) as total_nas_delay_minutes,
        coalesce(mf.total_weather_delay_minutes, 0) as total_weather_delay_minutes,
        coalesce(mf.total_security_delay_minutes, 0) as total_security_delay_minutes,
        coalesce(mf.total_external_delay_minutes, 0) as total_external_delay_minutes,
        coalesce(mf.total_delay_minutes, 0) as total_delay_minutes,

        coalesce(mcr.chronic_delay_carrier_route_count, 0) as chronic_delay_carrier_route_count,
        coalesce(mcr.chronic_delay_unique_routes_count, 0) as chronic_delay_unique_routes_count,
        coalesce(mcr.flights_on_chronic_delay_routes, 0) as flights_on_chronic_delay_routes,

        -- Daily run-rate (menghilangkan distorsi jumlah hari 28/29/30/31 per bulan)
        round(safe_divide(coalesce(mf.total_scheduled_flights, 0), mc.days_in_month), 1) as avg_daily_scheduled_flights,
        round(safe_divide(coalesce(mf.total_operated_flights, 0), mc.days_in_month), 1) as avg_daily_operated_flights,

        -- Rasio kinerja bulanan (0–100)
        round(
            safe_divide(mf.total_on_time_flights, mf.flights_with_valid_arr_delay) * 100,
            2
        ) as otp_rate_pct,
        round(
            safe_divide(mf.total_dep_delayed_flights, mf.flights_with_valid_dep_delay) * 100,
            2
        ) as dep_delay_rate_pct,
        round(
            safe_divide(mf.total_arr_delayed_flights, mf.flights_with_valid_arr_delay) * 100,
            2
        ) as arr_delay_rate_pct,
        round(
            safe_divide(mf.total_cancelled_flights, mf.total_scheduled_flights) * 100,
            2
        ) as cancellation_rate_pct,
        round(
            safe_divide(mf.severe_extreme_delay_flights, mf.flights_with_valid_arr_delay) * 100,
            2
        ) as severe_extreme_delay_rate_pct,
        round(
            safe_divide(coalesce(mcr.flights_on_chronic_delay_routes, 0), mf.total_operated_flights) * 100,
            2
        ) as chronic_delay_flight_share_pct,

        greatest(
            coalesce(mf.total_carrier_delay_minutes, 0),
            coalesce(mf.total_late_aircraft_delay_minutes, 0),
            coalesce(mf.total_nas_delay_minutes, 0),
            coalesce(mf.total_weather_delay_minutes, 0),
            coalesce(mf.total_security_delay_minutes, 0)
        ) as max_cause_delay_min

    from month_calendar mc

    left join monthly_flights mf
        on mc.flight_month_date = mf.flight_month_date

    left join monthly_chronic_routes mcr
        on mc.flight_month_date = mcr.flight_month_date

),

with_time_windows as (

    select
        *,

        -- Month-over-Month & Year-over-Year comparisons
        lag(total_operated_flights, 1) over (order by flight_month_date) as operated_flights_prev_month,
        lag(total_operated_flights, 12) over (order by flight_month_date) as operated_flights_prev_year,
        lag(otp_rate_pct, 1) over (order by flight_month_date) as otp_rate_prev_month,
        lag(otp_rate_pct, 12) over (order by flight_month_date) as otp_rate_prev_year,
        lag(cancellation_rate_pct, 1) over (order by flight_month_date) as cancellation_rate_prev_month,
        lag(cancellation_rate_pct, 12) over (order by flight_month_date) as cancellation_rate_prev_year,

        -- 3-Month Moving Averages (weighted untuk rates)
        round(avg(total_operated_flights) over (
            order by flight_month_date
            rows between 2 preceding and current row
        ), 0) as operated_flights_3m_ma,
        round(
            safe_divide(
                sum(total_on_time_flights) over (
                    order by flight_month_date
                    rows between 2 preceding and current row
                ),
                sum(flights_with_valid_arr_delay) over (
                    order by flight_month_date
                    rows between 2 preceding and current row
                )
            ) * 100,
            2
        ) as otp_rate_3m_ma_pct,
        round(
            safe_divide(
                sum(total_cancelled_flights) over (
                    order by flight_month_date
                    rows between 2 preceding and current row
                ),
                sum(total_scheduled_flights) over (
                    order by flight_month_date
                    rows between 2 preceding and current row
                )
            ) * 100,
            2
        ) as cancellation_rate_3m_ma_pct,

        -- 12-Month Moving Averages (menghilangkan musiman tahunan)
        round(avg(total_operated_flights) over (
            order by flight_month_date
            rows between 11 preceding and current row
        ), 0) as operated_flights_12m_ma,
        round(
            safe_divide(
                sum(total_on_time_flights) over (
                    order by flight_month_date
                    rows between 11 preceding and current row
                ),
                sum(flights_with_valid_arr_delay) over (
                    order by flight_month_date
                    rows between 11 preceding and current row
                )
            ) * 100,
            2
        ) as otp_rate_12m_ma_pct,

        -- Pre-COVID 2019 same-month baseline (untuk indeks pemulihan musiman)
        max(if(year = 2019, total_operated_flights, null)) over (partition by month) as baseline_2019_operated_flights,
        max(if(year = 2019, otp_rate_pct, null)) over (partition by month) as baseline_2019_otp_rate_pct,

        -- Year-to-Date (YTD) kumulatif
        sum(total_scheduled_flights) over (
            partition by year
            order by flight_month_date
            rows between unbounded preceding and current row
        ) as ytd_scheduled_flights,
        sum(total_operated_flights) over (
            partition by year
            order by flight_month_date
            rows between unbounded preceding and current row
        ) as ytd_operated_flights,
        sum(total_cancelled_flights) over (
            partition by year
            order by flight_month_date
            rows between unbounded preceding and current row
        ) as ytd_cancelled_flights,
        round(
            safe_divide(
                sum(total_on_time_flights) over (
                    partition by year
                    order by flight_month_date
                    rows between unbounded preceding and current row
                ),
                sum(flights_with_valid_arr_delay) over (
                    partition by year
                    order by flight_month_date
                    rows between unbounded preceding and current row
                )
            ) * 100,
            2
        ) as ytd_otp_rate_pct

    from monthly_base

),

final as (

    select
        * except (max_cause_delay_min),

        -- MoM & YoY deltas
        total_operated_flights - operated_flights_prev_month as operated_flights_mom_change,
        round(
            safe_divide(
                total_operated_flights - operated_flights_prev_month,
                operated_flights_prev_month
            ) * 100,
            2
        ) as operated_flights_mom_pct,

        total_operated_flights - operated_flights_prev_year as operated_flights_yoy_change,
        round(
            safe_divide(
                total_operated_flights - operated_flights_prev_year,
                operated_flights_prev_year
            ) * 100,
            2
        ) as operated_flights_yoy_pct,

        round(otp_rate_pct - otp_rate_prev_month, 2) as otp_rate_mom_diff_pct,
        round(otp_rate_pct - otp_rate_prev_year, 2) as otp_rate_yoy_diff_pct,
        round(cancellation_rate_pct - cancellation_rate_prev_month, 2) as cancellation_rate_mom_diff_pct,
        round(cancellation_rate_pct - cancellation_rate_prev_year, 2) as cancellation_rate_yoy_diff_pct,

        -- Indeks pemulihan terhadap bulan yang sama di 2019 (2019 = 100%)
        round(safe_divide(total_operated_flights, baseline_2019_operated_flights) * 100, 2) as volume_recovery_vs_2019_pct,
        round(otp_rate_pct - baseline_2019_otp_rate_pct, 2) as otp_diff_vs_2019_pct,

        -- Rata-rata durasi & ground operations
        round(safe_divide(total_delay_minutes, 60), 2) as total_delay_hours,
        round(safe_divide(sum_dep_delay_minutes, flights_with_valid_dep_delay), 2) as avg_dep_delay_minutes,
        round(safe_divide(sum_arr_delay_minutes_all, flights_with_valid_arr_delay), 2) as avg_arr_delay_minutes_all,
        round(safe_divide(sum_arr_delay_minutes_delayed, total_arr_delayed_flights), 2) as avg_arr_delay_minutes_delayed_only,
        round(safe_divide(sum_taxi_out_minutes, valid_taxi_out_flights), 2) as avg_taxi_out_minutes,
        round(safe_divide(sum_taxi_in_minutes, valid_taxi_in_flights), 2) as avg_taxi_in_minutes,

        -- Proporsi penyebab delay (0–100)
        round(safe_divide(total_carrier_delay_minutes, total_delay_minutes) * 100, 2) as carrier_delay_share_pct,
        round(safe_divide(total_late_aircraft_delay_minutes, total_delay_minutes) * 100, 2) as late_aircraft_delay_share_pct,
        round(safe_divide(total_nas_delay_minutes, total_delay_minutes) * 100, 2) as nas_delay_share_pct,
        round(safe_divide(total_weather_delay_minutes, total_delay_minutes) * 100, 2) as weather_delay_share_pct,
        round(safe_divide(total_security_delay_minutes, total_delay_minutes) * 100, 2) as security_delay_share_pct,
        round(safe_divide(total_external_delay_minutes, total_delay_minutes) * 100, 2) as external_delay_share_pct,

        case
            when otp_rate_pct is null then 'No Operations / No Data'
            when otp_rate_pct >= 85 then 'Excellent (>=85%)'
            when otp_rate_pct >= 80 then 'Good (80-85%)'
            when otp_rate_pct >= 70 then 'Fair (70-80%)'
            when otp_rate_pct >= 60 then 'Poor (60-70%)'
            else 'Critical (<60%)'
        end as otp_performance_band,

        case
            when total_operated_flights = 0 then 'No Operations'
            when total_delay_minutes = 0 then 'No Delay'
            when (
                case when total_carrier_delay_minutes = max_cause_delay_min then 1 else 0 end
                + case when total_late_aircraft_delay_minutes = max_cause_delay_min then 1 else 0 end
                + case when total_nas_delay_minutes = max_cause_delay_min then 1 else 0 end
                + case when total_weather_delay_minutes = max_cause_delay_min then 1 else 0 end
                + case when total_security_delay_minutes = max_cause_delay_min then 1 else 0 end
            ) > 1 then 'Multiple Causes'
            when total_carrier_delay_minutes = max_cause_delay_min then 'Carrier'
            when total_late_aircraft_delay_minutes = max_cause_delay_min then 'Late Aircraft'
            when total_nas_delay_minutes = max_cause_delay_min then 'NAS'
            when total_weather_delay_minutes = max_cause_delay_min then 'Weather'
            when total_security_delay_minutes = max_cause_delay_min then 'Security'
            else 'Unknown'
        end as dominant_delay_cause

    from with_time_windows

)

select * from final
