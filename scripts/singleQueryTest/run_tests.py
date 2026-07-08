import csv
from html import parser
import os
import sys
import argparse
import psycopg2
from psycopg2 import sql
from psycopg2.extensions import ISOLATION_LEVEL_AUTOCOMMIT, cursor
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

# Credenciais da Base de Dados (Ajusta a password se necessário)
DB_CONFIG = {
    "host": "localhost",
    "port": 5432,
    "dbname": "optd",
    "user": "optd",
    "password": "password" # Preenche se o teu contentor exigir password
}

# Cores para o terminal
CYAN, YELLOW, RED, GREEN, RESET = "\033[96m", "\033[93m", "\033[91m", "\033[92m", "\033[0m"

def print_color(text, color):
    print(f"{color}{text}{RESET}")

def execute_sql_file(cursor, filepath):
    """Lê um ficheiro SQL do disco e executa-o diretamente na base de dados."""
    if not os.path.exists(filepath):
        print_color(f"[ERRO] Ficheiro não encontrado: {filepath}", RED)
        sys.exit(1)
        
    cursor.execute(open(filepath, "r", encoding='utf-8',newline='\n').read()) 

def write_psql_format(file_handle, time_value):
    """Imita o output exato do psql para não quebrar o script de estatísticas."""
    file_handle.write(" total_time_miliseconds \n")
    file_handle.write("--------------------\n")
    file_handle.write(f"           {time_value:.3f}\n")
    file_handle.write("(1 row)\n\n")

def main(data_path, sql_files, output_dir, n_iterations, verbose=False):
    Path(output_dir).mkdir(parents=True, exist_ok=True)

    print_color("A tentar ligar à base de dados...", CYAN)
    try:
        conn = psycopg2.connect(**DB_CONFIG)
        # Modo Autocommit é OBRIGATÓRIO para poder executar o comando VACUUM
        conn.set_isolation_level(ISOLATION_LEVEL_AUTOCOMMIT)
        cursor = conn.cursor()
    except Exception as e:
        print_color(f"[ERRO FATAL] Não foi possível ligar ao PostgreSQL: {e}", RED)
        print_color("Verifica se o contentor está a correr e com a porta 5432 mapeada (-p 5432:5432).", RED)
        sys.exit(1)

    print_color("A executar o modelo de custos base...", CYAN)
    execute_sql_file(cursor, f"{sql_files}/postgres/uuid_cost_model.sql")
    execute_sql_file(cursor, f"{sql_files}/memo_uuid.sql")
    execute_sql_file(cursor, f"{sql_files}/postgres/aux_tables.sql")

    target_folder = Path(f"{data_path}/jobInsertsv2")
    files = [f for f in target_folder.iterdir() if f.is_file() and f.name.endswith('.sql')]

    exploration_sql_path = f"{sql_files}/postgres/exploration.sql"


    with open(exploration_sql_path, 'r', encoding='utf-8') as f:
        exploration_sql = f.read()

    # =====================================================================
    # BLOCO 1: TESTAR CADA QUERY INDIVIDUALMENTE
    # =====================================================================
    overall_times = {}
    for file_path in files:
        file_name = file_path.name
        output_file = Path(output_dir) / f"{file_name}.txt"
        
        print_color(f"\n========================================", YELLOW)
        print_color(f"A processar ficheiro: {file_name}", YELLOW)
        print_color(f"========================================", YELLOW)

        # 1. Restore
        print("  -> A preparar schema/dados iniciais...")
        execute_sql_file(cursor, f"{sql_files}/restore.sql")
    
        # 2. Inserir dados da query
        try:
            execute_sql_file(cursor,str(file_path))
        except Exception as e:
            print_color(f"  [ERRO] Falha na preparação do {file_name}: {e}", RED)
            continue

        print(f"  -> A executar {n_iterations} iterações via conexão direta...")
        
        
        for i in range(n_iterations):
            # Executa a exploração
            # 1. Limpar as mensagens guardadas de iterações anteriores
            del conn.notices[:]

            cursor.execute(exploration_sql)
            
            # 3. Ler o output gerado à procura do nosso tempo
            for notice in conn.notices:
                if 'TIME_RESULT:' in notice:
                    # Extrai o número do texto (ex: "TIME_RESULT:0.0152")
                    time_val = float(notice.split('TIME_RESULT:')[1].strip())
                    if time_val <= 0:
                        print_color(f"  [AVISO] Tempo inválido ({time_val}) na iteração {i+1} do {file_name}. Possível desvio de relógio.", YELLOW)
                    else:
                        overall_times.setdefault(file_name, []).append(time_val)
                        

            # Executa a limpeza MVCC fora do bloco da transação da exploração
            cursor.execute("VACUUM expression, expression_input, expression_scalar, memo_group;")
        if verbose:
            with open(output_file, "w", encoding="utf-8") as f:
                for time_val in overall_times[file_name]:
                    write_psql_format(f, time_val)
                    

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
    all_output_file = Path(output_dir) / "all.txt"


    
    
    for i in range(n_iterations):
        del conn.notices[:]

        cursor.execute(exploration_sql)
        
        # 3. Ler o output gerado à procura do nosso tempo
        for notice in conn.notices:
            if 'TIME_RESULT:' in notice:
                # Extrai o número do texto (ex: "TIME_RESULT:0.0152")
                time_val = float(notice.split('TIME_RESULT:')[1].strip())
                if time_val <= 0:
                    print_color(f"  [AVISO] Tempo inválido ({time_val}) na iteração {i+1} do teste simultâneo. Possível desvio de relógio.", YELLOW)
                else:
                    overall_times.setdefault("all", []).append(time_val)    
                    

        # Executa a limpeza MVCC fora do bloco da transação da exploração
        cursor.execute("VACUUM expression, expression_input, expression_scalar, memo_group;")

    if verbose:
        with open(all_output_file, "w", encoding="utf-8") as f:
            for time_val in overall_times["all"]:
                write_psql_format(f, time_val)

    cursor.close()
    conn.close()
    print_color(f"\nTestes concluídos com sucesso! Resultados em: {output_dir}", GREEN)

    generate_summary(overall_times, output_dir,  
                     title_desc="TEMPO TOTAL (Arquitetura Original)")

if __name__ == "__main__":
    # Configurar os argumentos da linha de comandos
    parser = argparse.ArgumentParser(description="Executa testes e avalia performance no PostgreSQL.")
    
    parser.add_argument("-d", "--data", type=str, default="data/jobBenchmark", 
                        help="Caminho para os dados do benchmark (predefinição: data/jobBenchmark)")
    
    parser.add_argument("-s", "--sql", type=str, default="sqlFiles", 
                        help="Caminho para a pasta de ficheiros SQL (predefinição: sqlFiles)")
    
    parser.add_argument("-o", "--output", type=str, default="outputs/job/singleQueryTests", 
                        help="Caminho para guardar os outputs e sumários (predefinição: outputs/job/singleQueryTests)")
    
    parser.add_argument("-n", "--iterations", type=int, default=10, 
                        help="Número de iterações de exploração por ficheiro (predefinição: 10)")
    parser.add_argument("-v", "--verbose", action="store_true", help="Ativar modo verbose, guardar informações sobre todos as execuções")

    args = parser.parse_args()
    
    main(args.data, args.sql, args.output, args.iterations, verbose=args.verbose)