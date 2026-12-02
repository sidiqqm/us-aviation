{{
    config(
        materialized = 'table',
        partition_by = {
            'field': 'flight_month_date',
            'data_type': 'date',
            'granularity': 'month'
        },
        cluster_by = ['us_region', 'is_major_hub', 'airport_code']
    )
}}

-- GRAIN       : Satu baris = satu flight_month_date × airport_id × carrier_id
-- DASHBOARD   : Dashboard 3 — Airport & Network Hub Congestion
-- CATATAN     : Menggabungkan metrik peran Origin (Outbound) dan Destination (Inbound)
--               agar Power BI tidak perlu mengelola inactive relationship (USERELATIONSHIP).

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

outbound_agg as (

    -- Early aggregation peran Origin (keberangkatan)
    select
        date_trunc(f.flight_date, month) as flight_month_date,
        f.origin_airport_id as airport_id,
        f.carrier_id,

        count(f.flight_id) as outbound_scheduled_flights,
        countif(f.is_cancelled = false) as outbound_operated_flights,
        countif(f.is_cancelled = true) as outbound_cancelled_flights,
        countif(f.is_cancelled = true and f.cancellation_code in ('B', 'C')) as outbound_cancelled_weather_nas_flights,
        countif(f.is_dep_delayed = true and f.is_cancelled = false) as outbound_dep_delayed_flights,
        countif(f.is_on_time = true and f.is_cancelled = false) as outbound_on_time_flights,
        countif(f.arr_delay_minutes is not null and f.is_cancelled = false) as outbound_valid_arr_delay_flights,
        countif(f.dep_delay_minutes is not null and f.is_cancelled = false) as outbound_valid_dep_delay_flights,

        sum(if(f.is_cancelled = false, f.dep_delay_minutes, null)) as sum_outbound_dep_delay_minutes,
        sum(if(f.is_cancelled = false, f.taxi_out_minutes, null)) as sum_taxi_out_minutes,
        countif(f.taxi_out_minutes is not null and f.is_cancelled = false) as valid_taxi_out_flights,

        sum(coalesce(f.nas_delay_minutes, 0)) as outbound_nas_delay_minutes,
        sum(coalesce(f.weather_delay_minutes, 0)) as outbound_weather_delay_minutes,
        sum(coalesce(f.total_cause_minutes, 0)) as outbound_total_cause_minutes

    from {{ ref('fact_flights') }} f
    group by
        flight_month_date,
        f.origin_airport_id,
        f.carrier_id

),

inbound_agg as (

    -- Early aggregation peran Destination (kedatangan)
    select
        date_trunc(f.flight_date, month) as flight_month_date,
        f.dest_airport_id as airport_id,
        f.carrier_id,

        count(f.flight_id) as inbound_scheduled_flights,
        countif(f.is_cancelled = false) as inbound_operated_flights,
        countif(f.is_cancelled = true) as inbound_cancelled_flights,
        countif(f.is_cancelled = true and f.cancellation_code in ('B', 'C')) as inbound_cancelled_weather_nas_flights,
        countif(f.is_arr_delayed = true and f.is_cancelled = false) as inbound_arr_delayed_flights,
        countif(f.is_on_time = true and f.is_cancelled = false) as inbound_on_time_flights,
        countif(f.arr_delay_minutes is not null and f.is_cancelled = false) as inbound_valid_arr_delay_flights,

        sum(if(f.is_cancelled = false, f.arr_delay_minutes, null)) as sum_inbound_arr_delay_minutes,
        sum(if(f.is_cancelled = false, f.taxi_in_minutes, null)) as sum_taxi_in_minutes,
        countif(f.taxi_in_minutes is not null and f.is_cancelled = false) as valid_taxi_in_flights,

        sum(coalesce(f.nas_delay_minutes, 0)) as inbound_nas_delay_minutes,
        sum(coalesce(f.weather_delay_minutes, 0)) as inbound_weather_delay_minutes,
        sum(coalesce(f.total_cause_minutes, 0)) as inbound_total_cause_minutes

    from {{ ref('fact_flights') }} f
    group by
        flight_month_date,
        f.dest_airport_id,
        f.carrier_id

),

combined as (

    select
        coalesce(o.flight_month_date, i.flight_month_date) as flight_month_date,
        coalesce(o.airport_id, i.airport_id) as airport_id,
        coalesce(o.carrier_id, i.carrier_id) as carrier_id,

        -- Outbound metrics
        coalesce(o.outbound_scheduled_flights, 0) as outbound_scheduled_flights,
        coalesce(o.outbound_operated_flights, 0) as outbound_operated_flights,
        coalesce(o.outbound_cancelled_flights, 0) as outbound_cancelled_flights,
        coalesce(o.outbound_cancelled_weather_nas_flights, 0) as outbound_cancelled_weather_nas_flights,
        coalesce(o.outbound_dep_delayed_flights, 0) as outbound_dep_delayed_flights,
        coalesce(o.outbound_on_time_flights, 0) as outbound_on_time_flights,
        coalesce(o.outbound_valid_arr_delay_flights, 0) as outbound_valid_arr_delay_flights,
        coalesce(o.outbound_valid_dep_delay_flights, 0) as outbound_valid_dep_delay_flights,
        coalesce(o.sum_outbound_dep_delay_minutes, 0) as sum_outbound_dep_delay_minutes,
        coalesce(o.sum_taxi_out_minutes, 0) as sum_taxi_out_minutes,
        coalesce(o.valid_taxi_out_flights, 0) as valid_taxi_out_flights,
        coalesce(o.outbound_nas_delay_minutes, 0) as outbound_nas_delay_minutes,
        coalesce(o.outbound_weather_delay_minutes, 0) as outbound_weather_delay_minutes,
        coalesce(o.outbound_total_cause_minutes, 0) as outbound_total_cause_minutes,

        -- Inbound metrics
        coalesce(i.inbound_scheduled_flights, 0) as inbound_scheduled_flights,
        coalesce(i.inbound_operated_flights, 0) as inbound_operated_flights,
        coalesce(i.inbound_cancelled_flights, 0) as inbound_cancelled_flights,
        coalesce(i.inbound_cancelled_weather_nas_flights, 0) as inbound_cancelled_weather_nas_flights,
        coalesce(i.inbound_arr_delayed_flights, 0) as inbound_arr_delayed_flights,
        coalesce(i.inbound_on_time_flights, 0) as inbound_on_time_flights,
        coalesce(i.inbound_valid_arr_delay_flights, 0) as inbound_valid_arr_delay_flights,
        coalesce(i.sum_inbound_arr_delay_minutes, 0) as sum_inbound_arr_delay_minutes,
        coalesce(i.sum_taxi_in_minutes, 0) as sum_taxi_in_minutes,
        coalesce(i.valid_taxi_in_flights, 0) as valid_taxi_in_flights,
        coalesce(i.inbound_nas_delay_minutes, 0) as inbound_nas_delay_minutes,
        coalesce(i.inbound_weather_delay_minutes, 0) as inbound_weather_delay_minutes,
        coalesce(i.inbound_total_cause_minutes, 0) as inbound_total_cause_minutes

    from outbound_agg o

    full outer join inbound_agg i
        on o.flight_month_date = i.flight_month_date
        and o.airport_id = i.airport_id
        and o.carrier_id = i.carrier_id

),

enriched as (

    select
        md.flight_date_key,
        c.flight_month_date,
        md.year,
        md.quarter,
        md.quarter_label,
        md.month,
        md.month_name,
        md.month_name_short,
        md.season,
        md.covid_period,

        c.airport_id,
        coalesce(da.airport_code, 'Unknown') as airport_code,
        coalesce(da.airport_name, 'Unknown') as airport_name,
        coalesce(da.city_name, 'Unknown') as city_name,
        da.state_code,
        coalesce(da.us_region, 'Other') as us_region,
        coalesce(da.is_major_hub, false) as is_major_hub,

        c.carrier_id,
        dc.carrier_code,
        dc.airline_name,
        dc.carrier_type,
        dc.is_big4_carrier,

        -- Total volume gabungan (Outbound + Inbound)
        c.outbound_scheduled_flights + c.inbound_scheduled_flights as total_airport_scheduled_flights,
        c.outbound_operated_flights + c.inbound_operated_flights as total_airport_operated_flights,
        c.outbound_cancelled_flights + c.inbound_cancelled_flights as total_airport_cancelled_flights,
        c.outbound_cancelled_weather_nas_flights + c.inbound_cancelled_weather_nas_flights as total_weather_nas_cancelled_flights,

        -- Outbound additive columns
        c.outbound_scheduled_flights,
        c.outbound_operated_flights,
        c.outbound_cancelled_flights,
        c.outbound_cancelled_weather_nas_flights,
        c.outbound_dep_delayed_flights,
        c.outbound_on_time_flights,
        c.outbound_valid_arr_delay_flights,
        c.outbound_valid_dep_delay_flights,
        c.sum_outbound_dep_delay_minutes,
        c.sum_taxi_out_minutes,
        c.valid_taxi_out_flights,
        c.outbound_nas_delay_minutes,
        c.outbound_weather_delay_minutes,
        c.outbound_total_cause_minutes,

        -- Inbound additive columns
        c.inbound_scheduled_flights,
        c.inbound_operated_flights,
        c.inbound_cancelled_flights,
        c.inbound_cancelled_weather_nas_flights,
        c.inbound_arr_delayed_flights,
        c.inbound_on_time_flights,
        c.inbound_valid_arr_delay_flights,
        c.sum_inbound_arr_delay_minutes,
        c.sum_taxi_in_minutes,
        c.valid_taxi_in_flights,
        c.inbound_nas_delay_minutes,
        c.inbound_weather_delay_minutes,
        c.inbound_total_cause_minutes

    from combined c

    inner join month_dates md
        on c.flight_month_date = md.flight_month_date

    left join {{ ref('dim_airport') }} da
        on c.airport_id = da.airport_id

    left join {{ ref('dim_carrier') }} dc
        on c.carrier_id = dc.carrier_id

),

final as (

    select
        *,

        -- Outbound KPIs
        round(
            safe_divide(outbound_dep_delayed_flights, outbound_valid_dep_delay_flights) * 100,
            2
        ) as outbound_dep_delay_rate_pct,

        round(
            safe_divide(outbound_on_time_flights, outbound_valid_arr_delay_flights) * 100,
            2
        ) as outbound_otp_rate_pct,

        round(
            safe_divide(outbound_cancelled_flights, outbound_scheduled_flights) * 100,
            2
        ) as outbound_cancellation_rate_pct,

        round(
            safe_divide(sum_outbound_dep_delay_minutes, outbound_valid_dep_delay_flights),
            2
        ) as avg_outbound_dep_delay_minutes,

        round(
            safe_divide(sum_taxi_out_minutes, valid_taxi_out_flights),
            2
        ) as avg_taxi_out_minutes,

        -- Inbound KPIs
        round(
            safe_divide(inbound_arr_delayed_flights, inbound_valid_arr_delay_flights) * 100,
            2
        ) as inbound_arr_delay_rate_pct,

        round(
            safe_divide(inbound_on_time_flights, inbound_valid_arr_delay_flights) * 100,
            2
        ) as inbound_otp_rate_pct,

        round(
            safe_divide(inbound_cancelled_flights, inbound_scheduled_flights) * 100,
            2
        ) as inbound_cancellation_rate_pct,

        round(
            safe_divide(sum_inbound_arr_delay_minutes, inbound_valid_arr_delay_flights),
            2
        ) as avg_inbound_arr_delay_minutes,

        round(
            safe_divide(sum_taxi_in_minutes, valid_taxi_in_flights),
            2
        ) as avg_taxi_in_minutes

    from enriched

)

select * from final
