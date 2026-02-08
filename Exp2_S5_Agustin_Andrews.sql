/* * BLOQUE PL/SQL ANÓNIMO
 * Autor: Agustín Andrews
    Para verificar los resultados:
    SELECT * FROM DETALLE_APORTE_SBIF;
    SELECT * FROM RESUMEN_APORTE_SBIF;
 */


-- 0. Habilita output y define formato de fechas
SET SERVEROUTPUT ON;
ALTER SESSION SET NLS_DATE_FORMAT = 'DD/MM/YYYY';


-- 1. Definición Variable paramétrica de año con Bind 
VARIABLE b_anio_proceso NUMBER;

-- 2. Asignación de valor del periodo a considerar
EXEC :b_anio_proceso := 2026;

DECLARE
    -- 102: Avance en Efectivo
    -- 103: Súper Avance en Efectivo
    TYPE t_arr_ids IS VARRAY(2) OF NUMBER;
    v_codigos t_arr_ids := t_arr_ids(102, 103);

    -- Registro para el cursor
    TYPE t_registro_trx IS RECORD (
        numrun          CLIENTE.numrun%TYPE,
        dvrun           CLIENTE.dvrun%TYPE,
        nro_tarjeta     TARJETA_CLIENTE.nro_tarjeta%TYPE,
        nro_transaccion TRANSACCION_TARJETA_CLIENTE.nro_transaccion%TYPE,
        fecha_trans     TRANSACCION_TARJETA_CLIENTE.fecha_transaccion%TYPE,
        monto_total     TRANSACCION_TARJETA_CLIENTE.monto_total_transaccion%TYPE,
        nombre_tipo     TIPO_TRANSACCION_TARJETA.nombre_tptran_tarjeta%TYPE -- Se necesita el nombre para el reporte
    );
    v_reg_trx t_registro_trx;

    -- Variables escalares
    v_porcentaje_aporte NUMBER(2);
    v_monto_aporte      NUMBER(10);
    v_mes_anno          VARCHAR2(6);
    v_anio_num          NUMBER := :b_anio_proceso; 
    v_contador_trx      NUMBER := 0;

    -- Excepciones
    e_monto_invalido EXCEPTION;
    e_error_integridad EXCEPTION;
    PRAGMA EXCEPTION_INIT(e_error_integridad, -1); 

    -- CURSOR 1 (Principal): Filtrado por IDs del VARRAY
    CURSOR cur_transacciones IS
        SELECT c.numrun,
            c.dvrun,
            ttc.nro_tarjeta,
            ttc.nro_transaccion,
            ttc.fecha_transaccion,
            ttc.monto_total_transaccion,
            tp.nombre_tptran_tarjeta -- Se obtiene el nombre para mostrarlo
        FROM TRANSACCION_TARJETA_CLIENTE ttc
        JOIN TARJETA_CLIENTE tc ON ttc.nro_tarjeta = tc.nro_tarjeta
        JOIN CLIENTE c ON tc.numrun = c.numrun
        JOIN TIPO_TRANSACCION_TARJETA tp ON ttc.cod_tptran_tarjeta = tp.cod_tptran_tarjeta
        WHERE EXTRACT(YEAR FROM ttc.fecha_transaccion) = v_anio_num
            AND ttc.cod_tptran_tarjeta IN (v_codigos(1), v_codigos(2)) -- Filtro por IDs
        ORDER BY ttc.fecha_transaccion, c.numrun;

    -- CURSOR 2 (Parametrizado): Tramos SBIF
    CURSOR cur_tramo_sbif(p_monto NUMBER) IS
        SELECT porc_aporte_sbif
        FROM TRAMO_APORTE_SBIF
        WHERE p_monto BETWEEN tramo_inf_av_sav AND tramo_sup_av_sav;

BEGIN
    -- Limpieza
    EXECUTE IMMEDIATE 'TRUNCATE TABLE DETALLE_APORTE_SBIF';
    EXECUTE IMMEDIATE 'TRUNCATE TABLE RESUMEN_APORTE_SBIF';

    -- Procesamiento
    OPEN cur_transacciones;
    LOOP
        FETCH cur_transacciones INTO v_reg_trx;
        EXIT WHEN cur_transacciones%NOTFOUND;

        v_contador_trx := v_contador_trx + 1;

        BEGIN
            -- Validación Monto
            IF v_reg_trx.monto_total <= 0 THEN
                RAISE e_monto_invalido;
            END IF;

            -- Obtener Porcentaje
            OPEN cur_tramo_sbif(v_reg_trx.monto_total);
            FETCH cur_tramo_sbif INTO v_porcentaje_aporte;
            IF cur_tramo_sbif%NOTFOUND THEN
                v_porcentaje_aporte := 0;
            END IF;
            CLOSE cur_tramo_sbif;

            -- Cálculo
            v_monto_aporte := ROUND(v_reg_trx.monto_total * v_porcentaje_aporte / 100);

            -- Inserción Detalle
            INSERT INTO DETALLE_APORTE_SBIF (
                numrun, dvrun, nro_tarjeta, nro_transaccion, 
                fecha_transaccion, tipo_transaccion, monto_transaccion, aporte_sbif
            ) VALUES (
                v_reg_trx.numrun, v_reg_trx.dvrun, v_reg_trx.nro_tarjeta, v_reg_trx.nro_transaccion,
                v_reg_trx.fecha_trans, v_reg_trx.nombre_tipo, v_reg_trx.monto_total, v_monto_aporte
            );

            -- Upsert Resumen
            v_mes_anno := TO_CHAR(v_reg_trx.fecha_trans, 'YYYYMM');

            UPDATE RESUMEN_APORTE_SBIF
            SET monto_total_transacciones = monto_total_transacciones + v_reg_trx.monto_total,
                aporte_total_abif = aporte_total_abif + v_monto_aporte
            WHERE mes_anno = v_mes_anno
                AND tipo_transaccion = v_reg_trx.nombre_tipo;

            IF SQL%ROWCOUNT = 0 THEN
                INSERT INTO RESUMEN_APORTE_SBIF (
                    mes_anno, tipo_transaccion, monto_total_transacciones, aporte_total_abif
                ) VALUES (
                    v_mes_anno, v_reg_trx.nombre_tipo, v_reg_trx.monto_total, v_monto_aporte
                );
            END IF;

        EXCEPTION
            WHEN e_monto_invalido THEN
                DBMS_OUTPUT.PUT_LINE('Monto inválido en TRX: ' || v_reg_trx.nro_transaccion);
            WHEN e_error_integridad THEN
                DBMS_OUTPUT.PUT_LINE('Error duplicado en TRX: ' || v_reg_trx.nro_transaccion);
            WHEN OTHERS THEN
                DBMS_OUTPUT.PUT_LINE('Error inesperado: ' || SQLERRM);
        END;
        
    END LOOP;
    CLOSE cur_transacciones;

    COMMIT;
    DBMS_OUTPUT.PUT_LINE('Proceso finalizado. Total registros procesados: ' || v_contador_trx);
END;
/