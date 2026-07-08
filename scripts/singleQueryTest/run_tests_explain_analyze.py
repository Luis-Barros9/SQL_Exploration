import os
import sys
import argparse
import psycopg2
from psycopg2 import sql
from psycopg2.extensions import ISOLATION_LEVEL_AUTOCOMMIT
from pathlib import Path
import re
import statistics
import csv




def get_stats(times):
    """Função auxiliar para calcular estatísticas."""
    count = len(times)
    return {
        "count": count,
        "min": min(times) if count > 0 else 0,
        "max": max(times) if count > 0 else 0,
        "mean": statistics.mean(times) if count > 0 else 0,
        "std": statistics.stdev(times) if count > 1 else 0.0
    }

def generate_summary(data, directory_path, type="", title_desc="ESTATÍSTICAS"):
    target_dir = Path(directory_path)

    if not target_dir.exists() or not target_dir.is_dir():
        print(f"Erro: O diretório '{directory_path}' não foi encontrado.")
        return

    # --- 1. Definição de nomes de ficheiros ---
    suffix = f"_{type}" if type else ""
    summary_path = target_dir / f"summary{suffix}.txt"
    csv_path = target_dir / f"sql_exploration{suffix}.csv"

    # --- 2. Escrita do Ficheiro TXT (Mantido o teu formato) ---
    query_means = {}
    with open(summary_path, 'w', encoding='utf-8') as f:
        if data:
            # Cabeçalho TXT
            header = f"{'Query':<10} | {'Count':<7} | {'Min (ms)':<10} | {'Max (ms)':<10} | {'Média (ms)':<10} | {'Desvio Pad (ms)':<10}"
            f.write("-" * 75 + "\n" + f"{title_desc} - POR QUERY INDIVIDUAL\n" + "-" * 75 + "\n")
            f.write(header + "\n" + "-" * 75 + "\n")

            for query in sorted(data.keys()):
                if query == "all": continue
                stats = get_stats(data[query])
                query_means[query] = stats['mean']
                
                row = f"{query:<10} | {stats['count']:<7} | {stats['min']:<10.3f} | {stats['max']:<10.3f} | {stats['mean']:<10.3f} | {stats['std']:<10.3f}"
                f.write(row + "\n")
                
            # Médias Globais
            if query_means:
                f.write("\n" + "-" * 75 + "\n" + f"{title_desc} - GLOBAIS\n" + "=" * 75 + "\n")
                f.write(f"{'Média Global:':<35} {statistics.mean(query_means.values()):.3f} ms\n")

        if data.get("all"):
            stats = get_stats(data["all"])
            f.write("\n" + "-" * 75 + "\n" + f"{title_desc} - EXECUÇÃO SIMULTÂNEA\n" + "=" * 75 + "\n")
            f.write(f"{'Média:':<35} {stats['mean']:.3f} ms\n")

    # --- 3. Escrita do Ficheiro CSV ---
    with open(csv_path, 'w', encoding='utf-8', newline='') as csvfile:
        writer = csv.writer(csvfile,delimiter=';')
        writer.writerow(['query', 'count', 'min', 'max', 'mean', 'std'])

        
        # Escrever queries individuais
        for query in sorted(data.keys()):
            query_name = query.split('_')[0]
            if query == "all": continue
            stats = get_stats(data[query])
            writer.writerow([query_name, stats['count'], f"{stats['min']:.3f}", f"{stats['max']:.3f}", f"{stats['mean']:.3f}", f"{stats['std']:.3f}"])
            
        # Escrever "all" no final
        if "all" in data:
            stats = get_stats(data["all"])
            writer.writerow(["all", stats['count'], f"{stats['min']:.3f}", f"{stats['max']:.3f}", f"{stats['mean']:.3f}", f"{stats['std']:.3f}"])

    print(f" -> Relatórios gerados: {summary_path.name} e {csv_path.name}")


'''
def generate_summary(data, directory_path, type="", title_desc="ESTATÍSTICAS"):
    target_dir = Path(directory_path)

    if not target_dir.exists() or not target_dir.is_dir():
        print(f"Erro: O diretório '{directory_path}' não foi encontrado.")
        return

    out_filename = "summary.txt"
    if type is not None and type != "":
        out_filename = f"summary_{type}.txt"

    query_means = {}
    summary_path = target_dir / out_filename
    

    with open(summary_path, 'w', encoding='utf-8') as f:
        if data:
            header = f"{'Query':<10} | {'Count':<7} | {'Min (ms)':<10} | {'Max (ms)':<10} | {'Média (ms)':<10} | {'Desvio Pad (ms)':<10}"
            f.write("-" * 75 + "\n")
            f.write(f"{title_desc} - POR QUERY INDIVIDUAL\n")
            f.write("-" * 75 + "\n")
            f.write(header + "\n")
            f.write("-" * 75 + "\n")

            for query in sorted(data.keys()):
                if query == "all":
                    continue
                times = data[query]
                count = len(times)
                t_min = min(times)
                t_max = max(times)
                t_mean = statistics.mean(times)
                t_std = statistics.stdev(times) if count > 1 else 0.0

                query_means[query] = t_mean
                row = f"{query:<10} | {count:<7} | {t_min:<10.3f} | {t_max:<10.3f} | {t_mean:<10.3f} | {t_std:<10.3f}"
                f.write(row + "\n")
                
            f.write("\n" + "-" * 75 + "\n")
            f.write(f"{title_desc} - GLOBAIS (Baseadas nas médias individuais)\n")
            f.write("=" * 75 + "\n")
            
            all_means = list(query_means.values())
            if all_means:
                global_mean = statistics.mean(all_means)
                global_stdev = statistics.stdev(all_means) if len(all_means) > 1 else 0.0
                max_query = max(query_means, key=query_means.get)
                min_query = min(query_means, key=query_means.get)
                
                f.write(f"{'Média Global de todas as Queries:':<35} {global_mean:.3f} ms\n")
                f.write(f"{'Desvio Padrão das Médias:':<35} {global_stdev:.3f} ms\n")
                f.write(f"{'Query com MAIOR média:':<35} {max_query} ({query_means[max_query]:.3f} ms)\n")
                f.write(f"{'Query com MENOR média:':<35} {min_query} ({query_means[min_query]:.3f} ms)\n")

        if data["all"]:
            count = len(data["all"])
            t_min = min(data["all"])
            t_max = max(data["all"])
            t_mean = statistics.mean(data["all"])
            t_std = statistics.stdev(data["all"]) if count > 1 else 0.0

            f.write("\n" + "-" * 75 + "\n")
            f.write(f"{title_desc} - EXECUÇÃO SIMULTÂNEA\n")
            f.write("=" * 75 + "\n")
            f.write(f"{'Contagem de Execuções:':<35} {count}\n")
            f.write(f"{'Tempo Mínimo:':<35} {t_min:.3f} ms\n")
            f.write(f"{'Tempo Máximo:':<35} {t_max:.3f} ms\n")
            f.write(f"{'Tempo Médio:':<35} {t_mean:.3f} ms\n")
            f.write(f"{'Desvio Padrão:':<35} {t_std:.3f} ms\n")
            
    print(f" -> Relatório gerado: {out_filename}")

'''

DB_CONFIG = {
    "host": "localhost",
    "port": 5432,
    "dbname": "optd",
    "user": "optd",
    "password": "password"
}

CYAN, YELLOW, RED, GREEN, RESET = "\033[96m", "\033[93m", "\033[91m", "\033[92m", "\033[0m"

def print_color(text, color):
    print(f"{color}{text}{RESET}")

def execute_sql_file(cursor, filepath):
    """Lê um ficheiro SQL do disco e executa-o diretamente na base de dados."""
    if not os.path.exists(filepath):
        print_color(f"[ERRO] Ficheiro não encontrado: {filepath}", RED)
        sys.exit(1)
        
    cursor.execute(open(filepath, "r", encoding='utf-8',newline='\n').read()) 

def write_psql_format(file_handle, time_value, header="total_time_miliseconds"):
    file_handle.write(f" {header} \n")
    file_handle.write("-" * len(header) + "\n")
    file_handle.write(f"           {time_value:.3f}\n")
    file_handle.write("(1 row)\n\n")

def split_sql_safely(sql_text):
    comandos = []
    buffer = []
    in_do_block = False
    for line in sql_text.splitlines():
        buffer.append(line)
        if '$$' in line:
            in_do_block = not in_do_block
        if line.strip().endswith(';') and not in_do_block:
            comandos.append('\n'.join(buffer))
            buffer = []
    if buffer and ''.join(buffer).strip():
        comandos.append('\n'.join(buffer))
    return comandos

def main(data_path, sql_files, output_dir, n_iterations,verbose=False):
    Path(output_dir).mkdir(parents=True, exist_ok=True)

    print_color("A tentar ligar à base de dados...", CYAN)
    try:
        conn = psycopg2.connect(**DB_CONFIG)
        conn.set_isolation_level(ISOLATION_LEVEL_AUTOCOMMIT)
        cursor = conn.cursor()
    except Exception as e:
        print_color(f"[ERRO FATAL] Não foi possível ligar ao PostgreSQL: {e}", RED)
        sys.exit(1)

    print_color("A executar o modelo de custos base...", CYAN)
    execute_sql_file(cursor, f"{sql_files}/postgres/cm_explain_analyze.sql")
    execute_sql_file(cursor, f"{sql_files}/memo_uuid.sql")
    execute_sql_file(cursor, f"{sql_files}/postgres/aux_tables.sql")

    target_folder = Path(f"{data_path}/jobInsertsv2")
    files = [f for f in target_folder.iterdir() if f.is_file() and f.name.endswith('.sql')]

    exploration_sql_path = f"{sql_files}/postgres/exploration_explain_analyze.sql"
    with open(exploration_sql_path, 'r', encoding='utf-8') as f:
        exploration_sql = f.read()


    # =====================================================================
    # BLOCO 1: TESTAR CADA QUERY INDIVIDUALMENTE
    # =====================================================================
    overall_times = {}
    execution_times = {}
    planning_times = {}


    for file_path in files:
        file_name = file_path.name
        
        
        print_color(f"\n========================================", YELLOW)
        print_color(f"A processar ficheiro: {file_name}", YELLOW)
        print_color(f"========================================", YELLOW)

        print("  -> A preparar schema/dados iniciais...")
        execute_sql_file(cursor, f"{sql_files}/restore.sql")
        try:
            execute_sql_file(cursor, str(file_path))
        except Exception as e:
            print_color(f"  [ERRO] Falha na preparação do {file_name}: {e}", RED)
            continue

        print(f"  -> A executar {n_iterations} iterações...")
        

        for i in range(n_iterations):
            del conn.notices[:]
            
            iter_planning_time = 0.0
            iter_execution_time = 0.0
            iter_total_time = None

            cursor.execute(exploration_sql)

            while conn.notices:
                notice = conn.notices.pop(0)
                #if i == 0 and file_name == files[0].name:  # Apenas imprime para a primeira query na primeira iteração
                #   print(f"DEBUG: Notice received (iteração {i}): {notice.strip()}")
                if 'TIME_RESULT:' in notice:    
                    iter_total_time = float(notice.split('TIME_RESULT:')[1].strip())
                    if iter_total_time <= 0:
                        print_color(f"  [AVISO] Tempo inválido ({iter_total_time}) na iteração {i+1} do {file_name}. Possível desvio de relógio.", YELLOW)
                        iter_total_time = None  # Ignorar este valor
                        break  # Sai do loop de notices para esta iteração
                elif 'PLAN_TIME:' in notice:
                    match = re.search(r"Planning Time: (.*)ms\.*", notice)
                    if match:
                        iter_planning_time += float(match.group(1))
                    else:
                        print(f"Aviso: Não foi possível extrair o tempo de planeamento da notice: {notice.strip()}")
                elif 'EXEC_TIME:' in notice:
                    match = re.search(r"Execution Time: (.*)ms\.*", notice)
                    if match:
                        iter_execution_time += float(match.group(1))
                    else:
                        print(f"Aviso: Não foi possível extrair o tempo de execução da notice: {notice.strip()}")

           
            if iter_total_time is not None:
                overall_times.setdefault(file_name, []).append(iter_total_time)
                planning_times.setdefault(file_name, []).append(iter_planning_time)
                execution_times.setdefault(file_name, []).append(iter_execution_time)
            
            cursor.execute("VACUUM expression, expression_input, expression_scalar, memo_group;")
        
        if verbose:
            output_file_total = Path(output_dir) / f"{file_name}.txt"
            output_file_plan  = Path(output_dir) / f"{file_name}_planning.txt"
            output_file_exec  = Path(output_dir) / f"{file_name}_execution.txt"
            with open(output_file_total, "w", encoding="utf-8") as ftot, \
                open(output_file_plan, "w", encoding="utf-8") as fplan, \
                open(output_file_exec, "w", encoding="utf-8") as fexec:
                for t in overall_times[file_name]:
                    write_psql_format(ftot, t, "total_time_miliseconds")
                for t in planning_times[file_name]:
                    write_psql_format(fplan, t, "planning_time_miliseconds")
                for t in execution_times[file_name]:
                    write_psql_format(fexec, t, "execution_time_miliseconds")


    # =====================================================================
    # BLOCO 2: TESTAR TODAS AS QUERIES EM SIMULTÂNEO
    # =====================================================================
    print_color(f"\n========================================", YELLOW)
    print_color(f"Executar com todos os planos lógicos em simultâneo", YELLOW)
    print_color(f"========================================", YELLOW)

    execute_sql_file(cursor, f"{sql_files}/restore.sql")

    for file_path in files:
        file_name = file_path.name
        try:
            execute_sql_file(cursor, str(file_path))
        except Exception as e:
            print_color(f"  [ERRO] Falha na preparação do {file_name}: {e}", RED)
            sys.exit(1)

    print(f"  -> A executar {n_iterations} iterações simultâneas...")
        
    for i in range(n_iterations):
        del conn.notices[:]
        iter_planning_time = 0.0
        iter_execution_time = 0.0
        iter_total_time = None


        

        cursor.execute(exploration_sql)

        while conn.notices:
            notice = conn.notices.pop(0)
            if 'TIME_RESULT:' in notice:
                iter_total_time = float(notice.split('TIME_RESULT:')[1].strip())
                if iter_total_time <= 0:
                    print_color(f"  [AVISO] Tempo inválido ({iter_total_time}) na iteração {i+1} do teste simultâneo. Possível desvio de relógio.", YELLOW)
                    iter_total_time = None  # Ignorar este valor
                    break  # Sai do loop de notices para esta iteração
            elif 'PLAN_TIME:' in notice:
                match = re.search(r"Planning Time: (.*)ms\.*", notice)
                if match:
                    iter_planning_time += float(match.group(1))
            elif 'EXEC_TIME:' in notice:
                match = re.search(r"Execution Time: (.*)ms\.*", notice)
                if match:
                    iter_execution_time += float(match.group(1))

        if iter_total_time is not None:
            overall_times.setdefault("all", []).append(iter_total_time)
            planning_times.setdefault("all", []).append(iter_planning_time)
            execution_times.setdefault("all", []).append(iter_execution_time)
        
        cursor.execute("VACUUM expression, expression_input, expression_scalar, memo_group;")
    
    if verbose:
        all_output_tot = Path(output_dir) / "all.txt"
        all_output_plan = Path(output_dir) / "all_planning.txt"
        all_output_exec = Path(output_dir) / "all_execution.txt"

        with open(all_output_tot, "w", encoding="utf-8") as ftot, \
            open(all_output_plan, "w", encoding="utf-8") as fplan, \
            open(all_output_exec, "w", encoding="utf-8") as fexec:
            for t in overall_times["all"]:
                write_psql_format(ftot, t, "total_time_miliseconds")
            for t in planning_times["all"]:
                write_psql_format(fplan, t, "planning_time_miliseconds")
            for t in execution_times["all"]:
                write_psql_format(fexec, t, "execution_time_miliseconds")

        
    cursor.close()
    conn.close()
    print_color(f"\nTestes concluídos com sucesso! A gerar sumários estatísticos...", GREEN)

    # =====================================================================
    # BLOCO 3: GERAÇÃO DE SUMÁRIOS
    # =====================================================================
    generate_summary(overall_times, output_dir,  
                     title_desc="TEMPO TOTAL (Arquitetura Original)")
    
    generate_summary(planning_times, output_dir,
                     type="planning", title_desc="TEMPO DE PLANEAMENTO (EXPLAIN)")
    
    generate_summary(execution_times, output_dir,
                     type="execution", title_desc="TEMPO DE EXECUÇÃO (EXPLAIN)")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Executa testes e avalia performance no PostgreSQL.")
    parser.add_argument("-d", "--data", type=str, default="data/jobBenchmark", help="Caminho para os dados do benchmark")
    parser.add_argument("-s", "--sql", type=str, default="sqlFiles", help="Caminho para a pasta de ficheiros SQL")
    parser.add_argument("-o", "--output", type=str, default="outputs/jobx/singleQueryTests", help="Caminho para outputs")
    parser.add_argument("-n", "--iterations", type=int, default=10, help="Número de iterações")
    parser.add_argument("-v", "--verbose", action="store_true", help="Ativar modo verbose, guardar informações sobre todos as execuções")

    
    
    args = parser.parse_args()

    
    main(args.data, args.sql, args.output, args.iterations,args.verbose)